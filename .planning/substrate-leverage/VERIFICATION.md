# Substrate Leverage — Wave 4 Unit A: Adversarial Verification

Verifier stance: adversarial. Every Wave 1–3 claim was treated as false
until re-proven live. Probes re-run 2026-12-20T00:35–00:38Z
(11:35–11:38 AEDT) through the `custom.substrate` connector helper,
read-only. New evidence: programme `evidence/` files 21–37. No writes
to any Substrate store, no keypair material, no local-plane changes,
no VPS work, no pushes.

Base for all four branches: `origin/main` `4b98f3d5`.

## 1. Verdict-diff table

| Resource | Census verdict (W1) | Today's probe verdict | Tool behaviour verdict |
| --- | --- | --- | --- |
| Solana devnet (`substrate-solana-devnet`) | not_configured (no existing surface) | SAME — roster still 97 tools, none solana/ledger/anchor (ev. 34); `warehouse_search "solana anchor"` still `state: ok`, zero hits, byte-identical (ev. 22 vs 15); `wh_anchors` still 83 rows, newest 2026-12-11 (ev. 21) | Construct + verify are real local tools and answer `reachable-and-answering` live (by design — they are not config-gated); submit returns the correct `not_configured` envelope naming the W64 owner switch. See §3 note on the brief's premise |
| Substrate Databend (`substrate-databend`) | reachable-and-answering | SAME — `warehouse_status` identical except latencyMs 193→103 (ev. 21 vs 10); `warehouse_coverage` byte-identical (ev. 23 vs 17); 23 tables / 20,691 rows; sync newest still 2026-12-19T23:02Z | Warehouse tool on today's payload: `reachable-and-answering`, freshness `mirror`; search zero-hit → `reachable-but-empty`. Live with `SUBSTRATE_URL` unset: `not_configured` envelope, correct |
| TimescaleDB (`substrate-timescaledb`) | reachable-and-answering (indirect, fabric) | SAME — fabric `timescaledb-index: ok` (ev. 24); `migration_health` byte-identical incl. `unavailable: ["index: schema_migrations could not be read"]` (ev. 30 vs 13) | Fabric tool on today's payload: `reachable-and-answering`, degraded inactive. Note: the migration `unavailable` marker lives in `migration_health`, a surface the fabric tool never reads — it does not reach any envelope (see defect D2 family, §2c) |
| GreptimeDB (`substrate-greptimedb`) | reachable-and-answering (indirect, fabric) | SAME — fabric `greptime: ok` (ev. 24); `events_query` returns current hash-chained events, newest 2026-12-20T00:37Z (ev. 33 vs 16) | Fabric tool: `reachable-and-answering` on today's payload |
| DragonflyDB (`substrate-dragonflydb`) | reachable-and-answering (indirect, fabric health only) | SAME — fabric `dragonfly: ok` (ev. 24); `wh_cache_snapshot` still 995 rows (ev. 21) | Fabric tool: `reachable-and-answering` (health depth, as contracted) |
| Anda Brain (`substrate-anda`) | reachable-and-answering (indirect, fabric) | SAME — fabric `anda: ok` (ev. 24); today's `memory_brief` reports `anda: ready`, version 0.14.2, latency 5 ms (ev. 26; census brief said `connecting` / 91 ms — the brief path improved, verdict unchanged) | Fabric tool: `reachable-and-answering` on today's payload; absent-resource behaviour is defective — see D1 (§2b) |
| Hindsight (`substrate-hindsight`) | reachable-and-answering (degraded recall path) | SAME — `memory_search "Omega Prime"` again `entries: []`, `degraded: true`, reason `recall-timeout: sub-claude-code: budget exceeded`, byte-identical except timestamps (ev. 25 vs 05); `memory_brief` answers with fresher content (newest action 23:32Z, ev. 26 vs 03); fabric `hindsight: ok` | Memory tool on today's real payloads: `reachable-and-answering` carrying the brief data with `degraded.active: true`, `source_field: memory_search.degraded` — exactly architecture §4 rule 4. Live config-gated: `not_configured`, correct |
| LightRAG (`substrate-lightrag`) | reachable-but-empty | **CHANGED** — `docs_rag_state` now `state: ERROR`, `consecutiveFailures: 24`, `lastReason: "breaker open after 24 failures: docs_search: degraded"` (ev. 28 vs 12: was IDLE, 0 failures). `docs_lightrag_query` now returns `degraded: true`, `reason: "rag breaker open"`, `fallback: "hindsight"`, serving a Hindsight-fallback chunk (score 0) instead of LightRAG's own "No relevant context found" chunk; graph still 0 entities / 0 relations (ev. 27 vs 06b). Fabric still reports `lightrag: ok` (ev. 24) — the fabric health bit and the RAG state surface now disagree | Corpus tool on today's payload: `unknown`, `degraded.active: true` (reason `rag breaker open`), provenance state `ERROR` — the tool honestly refuses to repeat the census's `reachable-but-empty`. Tool behaviour CORRECT; the resource degraded underneath it |

Cross-checks that also held: substrate roster still **97 tools**
(ev. 34); `planning_status` byte-identical (ev. 29 vs 02);
`corpus_status` identical except `lagSeconds` clock drift
(59,387 → 65,158; still 514 active docs, ev. 31 vs 04); `docs_search`
with the correct `question` argument returns the same score-0
Hindsight-bank chunk (ev. 32b), and with the wrong argument name it
still fails fast with MCP -32602 naming the field (ev. 32) — the
census's two LightRAG failure shapes both reproduce.

## 2. Adversarial cases (beyond the shipped tests)

Shipped suites re-run first, shaped as claimed: **w2
`test_substrate_leverage.py`: 19 passed. w3a
`test_solana_anchor.py`: 16 passed. w3b docs tests
(`test_docs.py` + `test_public_repo.py`): 33 passed.** (Main-clone
`.venv` interpreter; system python3 has no pytest — known
environment fact.)

Live exercise, real `SubstrateClient` with `SUBSTRATE_URL` unset:
the four leverage tools each return `status: not_configured`,
`error: "not_configured: substrate gateway is not configured"`,
degraded inactive. The fabric tool returns a single
`substrate-databend` envelope on this path (exception path — it
cannot enumerate resources it never reached; acceptable, recorded).
Solana: construct → `reachable-and-answering` with a well-formed
record; verify of that record → `reachable-and-answering`; submit →
`not_configured` naming the W64 switch, no submission attempted.

| Case | Result | Evidence |
| --- | --- | --- |
| (a) `memory_search` payload `degraded: true` with **non-empty** entries; brief fails / raises / answers | **PASS** — brief fails or raises: `status: unknown`, `data: null`, degraded active with verbatim reason, never `reachable-but-empty`. Brief answers: `reachable-and-answering` with brief data, degraded block still active, `source_field: memory_search.degraded`. Matches architecture §4 rules 2–4. Observation (not a defect): the non-empty entries inside the degraded payload are discarded wholesale; the contract treats degraded-payload content as not-data (§4 rule 6 covers derived/placeholder content; real entries are not explicitly addressed — a coordinator ruling could refine this, the code's reading is the conservative one) | §2 run output, w4 session |
| (b) Fabric payload with one resource (`anda`) missing entirely | **FAIL — defect D1** — the tool returns 6 well-formed envelopes and **no envelope at all** for the missing resource: no `unknown`, no degraded marker, nothing a consumer can distinguish from "not a resource". Architecture §3 promises "one envelope per resource"; the module docstring narrows this to "per leverage resource *reported* by `fabric_status`", so code and contract disagree about absence. File: `omega_prime/tools/substrate_leverage.py`, `leverage_fabric_status` (w2 branch, commit `c62fd4ae`) — iterates `payload["resources"]` only; absence is unrepresentable. Reproduction: fake client returning today's ev. 24 payload minus the `anda` entry → 6 envelopes, resources = databend, dragonflydb, greptimedb, hindsight, lightrag, timescaledb | §2 run output |
| (c) Warehouse payload with an `unavailable` entry inside a successful response (top-level, shape taken from `migration_health` ev. 13/30) | **PASS** — `status: unknown`, `data: null`, `degraded.active: true`, reason = the unavailable entry verbatim, `source_field: "unavailable"`, provenance state `ok`, freshness `mirror`. Matches architecture §4 rule 1 | §2 run output |
| (c2) Same marker nested inside a table entry (`tables[0].unavailable`) | **FAIL — defect D2** — marker is invisible: `status: reachable-and-answering`, degraded inactive, and the shaped table silently drops the field. `_detect_degraded` in `omega_prime/tools/substrate_leverage.py` (w2, `c62fd4ae`) inspects only the payload top level and a `detail` block. Any upstream surface that nests `unavailable` per-item defeats the degraded rule without a trace | §2 run output |

## 3. Spec cross-check (w3b switch pack vs landed code)

Landed names, verified from code, roster, and `mcp_server`
registration:

- w2 (`c62fd4ae`): `substrate_leverage_memory`,
  `substrate_leverage_corpus`, `substrate_leverage_warehouse`,
  `substrate_leverage_fabric_status` — roster entries in
  `omega-prime.yaml` match; `register_substrate_leverage_tools`
  wired in `mcp_server.py`.
- w3a (`474a91ce`): **three** tools —
  `substrate_solana_anchor_construct`,
  `substrate_solana_anchor_verify`, `substrate_solana_anchor_submit`
  (`SOLANA_ANCHOR_TOOL_NAMES` in
  `omega_prime/tools/solana_anchor.py`; roster + `mcp_server`
  registration match).
- Connector allowlist: **none** of the seven names is in
  `ALLOWED_TOOLS` in the `custom.omega-prime` helper — consistent
  with the specs (admission is an unapproved owner switch). No
  mismatch.

Mismatches:

- **M1 (material) — `allowlist-admission.md` counts the Solana side
  as ONE tool.** §1: "five tools — the four Wave 2 leverage tools
  plus the Wave 3 Solana tool"; §3 approves "exactly five names …
  and the Wave 3 Solana tool's registered name" (singular); §2 and
  the §4 risk table likewise treat it as a single name. Landed
  reality is three names, so admission executed as written would
  admit only one of construct/verify/submit and the switch's own
  total is wrong: the correct admission set is **seven** names
  (4 + 3), not five. The spec's safeguard ("never guessed", copy
  from the registry once landed) prevents a wrong name being
  admitted, but the count and the singular framing must be corrected
  before the owner is asked to approve it.
- **M2 (stale, self-flagged) — landed-state statements in both
  specs.** `solana-activation.md` §2 and `allowlist-admission.md`
  §2 state Unit A's branch "still stood at the base commit", files
  "not yet present", registered name "not evidenced". All false now
  (landed at `474a91ce`); both specs explicitly demanded
  re-verification before activation/admission, so this is honest
  staleness, not an error — but the pack should not go to the owner
  without an updated landed-state note naming the three tools.
- **M3 (minor) — `solana-activation.md` §8** says the submit half
  "keeps returning the structural `not_configured` envelope" —
  verified true live (§2). No mismatch in substance; noted because
  §8's "Everything [stays unchanged]" also silently omits that
  construct/verify are live local tools, which a reader could
  misread as nothing having landed.
- The four w2 names in `allowlist-admission.md` §2/§4 match the
  landed code exactly. `solana-activation.md` names no tool names,
  so it has no name-level mismatch; its file paths
  (`omega_prime/tools/solana_anchor.py`,
  `omega_prime/agent/anchor_payload.py`) and its construct/verify
  real + submit stub description all match `474a91ce`.

Brief-premise correction (not a branch defect): the Wave 4 brief
asked to confirm all seven new tools return `not_configured` live.
Construct and verify do not and should not — they are pure local
tools by design (architecture §9, solana spec §2); only submit is
config-gated. Verified behaviour matches the design, not the brief's
premise.

## 4. Local-plane audit (vs evidence 07 baseline)

Read-only; nothing under `~/workspace/harness/` was modified by this
verification or by any programme branch (see §5 — zero harness paths
in all four branch diffs). Today's readings (ev. 35):

- **Local NATS JetStream: answering.** `GET 127.0.0.1:8222/varz`
  returns server `harness-nats`, v2.10.22, `auth_required: true`;
  `/jsz` reports JetStream with the same store dir as the baseline.
  The process (pid 1047) is running. Server id differs from the
  baseline (`NCFVV7IIUSAUDXW3K63PJHH5YKB7SSA2NE72GCVAR2V2JLKQYZGRS6BP`
  vs baseline `NBQLTJJGTVXLJKAO4NQ4JW7HR7VAFRBODSB6UJB3ZKUBQRC36UGP577J`)
  — the server restarted since the census (consistent with a VM
  replacement); state is answering, identity is new. System-scope
  `systemctl is-active harness-nats.service` still reads `inactive`,
  same systemd/process disagreement the census recorded.
- **Local Databend: still down.** `harness-databend-meta` /
  `harness-databend-query` units still not found in the system
  scope; ports 28002 / 8080 / 8000 all connection-refused (curl
  code 000); no databend process. Binaries, configs, data and
  `RESTORE.md` under `~/workspace/harness/databend/` remain intact.
  Unchanged from the census baseline. **Not restored** — restoration
  is the parent seat's call, outside this programme.

## 5. Landing-train inventory

All branches from `origin/main` `4b98f3d5`, all unpushed.

| Branch | Commits | Files |
| --- | --- | --- |
| `substrate-leverage/w1-census` | `464e004d` census, `81303930` architecture | `docs/substrate-leverage/census.md`, `docs/substrate-leverage/architecture.md`, `docs/SUMMARY.md` links, 2 receipts (5 files, +834) |
| `substrate-leverage/w2-tools` | `c62fd4ae` tools, `5697e67f` receipt | `omega_prime/tools/substrate_leverage.py`, `omega_prime/substrate/client.py` (+86), `omega_prime/tests/test_substrate_leverage.py` (495 lines), roster +4, `mcp_server.py`, `tooling/catalog.py`, `docs/tool-catalog.md`, receipt (8 files, +1551/−1) |
| `substrate-leverage/w3-solana` | `474a91ce` | `omega_prime/agent/anchor_payload.py`, `omega_prime/tools/solana_anchor.py`, `omega_prime/tests/test_solana_anchor.py` (207 lines), roster +3, `mcp_server.py`, `tooling/catalog.py`, `docs/tool-catalog.md`, receipt (8 files, +704/−1) |
| `substrate-leverage/w3-specs` | `bbfdd7a1` | `docs/substrate-leverage/switches/` (8 files: README + 7 switches/records), `docs/SUMMARY.md`, receipt (10 files, +914) |

Harness paths in any branch diff: **none** (checked by name-only
diff grep on all four branches).

## 6. Landing recommendations

- **w1-census — LAND.** Every verdict re-probed: 7 of 8 SAME, and
  the one change (LightRAG) is a change in the world, not in the
  census — the census was accurate when taken. The local-Databend
  contradiction it recorded is confirmed again today.
- **w2-tools — LAND-WITH-FIXES.** Suites pass (19/19), live
  envelopes are correct in every path exercised, and the tool
  honestly surfaced today's LightRAG degradation. Fixes owed before
  or immediately after landing: D1 (fabric absence is silent —
  emit an `unknown` envelope for any expected leverage resource
  missing from the payload, or land a coordinator ruling that
  absence is out of contract and amend architecture §3 to say so)
  and D2 (`_detect_degraded` should also scan per-item markers in
  shaped collections, or the contract should state top-level-only
  detection). Neither fix blocks the other branches.
- **w3-solana — LAND.** 16/16 tests, live construct/verify/submit
  behaviour exactly as designed, no keypair material anywhere in
  the module (submit takes an opaque signer reference only), roster
  and server registration consistent.
- **w3-specs — LAND-WITH-FIXES.** Docs tests pass (33/33) and the
  pack is substantively accurate, but M1 must be corrected before
  the pack is put to the owner: `allowlist-admission.md` must
  approve **seven** names (naming all three Solana tools), and M2's
  stale landed-state paragraphs in `allowlist-admission.md` §2 and
  `solana-activation.md` §2 should be updated to the landed state
  (`474a91ce`, three registered names). Landing the docs with the
  wrong count would put a defective switch in front of the owner.

## Unverified

- Host tools against a *configured* gateway: `SUBSTRATE_URL` is
  unset in this environment by design, so live host reach remains
  unproven — the connector probes above are the live evidence, the
  host path is proven only to its `not_configured` gate and against
  fake clients shaped from real payloads.
- Whether LightRAG's breaker-open state (24 failures) recovers, and
  what is driving the repeated `docs_search: degraded` failures —
  outside this programme's read-only mandate; flagged for the
  parent seat.
- Rule adherence by future agents.
