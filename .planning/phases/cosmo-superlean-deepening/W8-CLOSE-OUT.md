# W8 — Close-out — phase record

Programme: cosmo-superlean-deepening (Space task 103) · Wave 8 (WZ)
Executed: 2026-12-31 (AEDT), seat 83254ca3, last in the owner's ruled order
(2026-12-31 13:18 AEDT: W5 first, then the port, then W7, then the close).

## Wave landings, all eight

| Wave | Landed as |
|---|---|
| W1 Census & design | Programme record (VM folder `w1/`: language census, QR/agents census, design) |
| W2 Skills fixed | PR #216 merged 1e8f4b3f |
| W3 Unsupported code migration | PRs #219 (removals, 5/5), #218 (console design, 5/5), #220 (omp-sandbox) |
| W4 Structured-output hook | PR #222 merged f5fd9c4b |
| W5 Quantum Rainforest full spec | Verification wave — substance pre-landed by phases 206/224 + sibling supercompute programme; record PR #479 merged 5746d067 (review 5/5) |
| W6 Agent-logic port | Absorption + boundary wave — substance pre-landed by phases 212–224, the tool re-port and the distro line; record PR #483 merged 40613c41 (review 5/5) |
| W7 Rust bulk-up | Census + verification wave — bulk pre-landed by the domain programmes (41,870 LOC / 12 crates); record PR #484 merged 444d5910 (review 4/5 → F-1 fixed → 5/5) |
| W8 Close-out | This record |

## Plane verification (read back 2026-12-31, project COSMO 6c09dc45)

Sub-issues of parent c527dc6f: W1–W7 all in state **Done** (5208e642),
sequences 10–16. W8 (f6b29cb0, seq 17) and the parent move to Done with this
record's landing — the last two state changes of the programme, verified by
the same read-back after the fact.

## .planning completeness

`.planning/phases/cosmo-superlean-deepening/` in the repo carries the W3,
W4, W5, W6, W7 and W8 phase records. The W1 census/design and W2's working
record live in the programme folder (`~/workspace/programmes/cosmo-superlean-deepening/w1/`,
`w2/`) with their landings on GitHub (PR #216) and in the Core run records —
named here so the split is a fact on the record, not a gap discovered later.

## Production verification (performed live at close)

The host flip landed during W7. Verified from Texas + the connector:

- `cosmo-host.service` **active**, release **8f0f97babd3f**.
- `GET /health` → **200**; `GET /ready` → **200**.
- `lead_roster_status` via custom.cosmo **answered by the live host**: MCP
  connections core / ultrathink / substrate / swarm / realm all holding live
  PIDs.
- `qua_gates_run` **executed on the live host** (the leverage pass owed since
  W5, when the transport was down): cargo legs green — cosmo_native 11/11,
  kernel 5/5, trading 8/8; **cargo_test_executor: 69 passed, 2 failed**
  (`tests::protocol::a_wait_ends_when_an_answer_is_full`,
  `tests::protocol::only_so_many_wait_at_once`, src/tests/mod.rs:204);
  **mix_test leg: exit 124 (host-side timeout) with 9 failures** named in the
  output (continuum reconciler/driver/flow tests among them). The returned
  output was truncated in transit, so legs beyond mix_test are not reported
  here either way.

Verdict, stated plainly: **production is up and serving; the gate battery is
not all-green.** The two non-green legs belong to the executor and continuum
lanes' follow-up (and the flip lane's FLIP-PROOF record), not to this
programme's waves; they are carried in the register below, unhidden.

## Remainders register (final — every item named, owned, none silently dropped)

| ID | Item | Owner / home |
|---|---|---|
| FP-W5-1 | CognitiveOS Runtime enablement — implementation at full spec, still default-off and unwired on the live host; enabling is a production act (flag + wiring + live-plane proof) | Owner / flip lane — FLIP-PROOF register |
| R-W6-1 | JobsTest baseline failure: `Jobs.start` accepts a NUL-byte command (test/agent/jobs_test.exs:192), reproduced on unmodified main | Agent-harness lane (adjacent to Cosmo-50 A-10's area) |
| R-W6-2 | Omp DAP debugger tail — only `dap_stop` served; full DAP deferred by the W1 design, no consumer named | Uncommissioned — design record |
| R-W6-3 | LSP op-parity depth — broker reads landed; full 14-op parity unverified | Tool re-port line's records |
| R-W7-1 | Console migration tranches T1–T9 — parked under the W3 design's DP1 default (Space stays canonical through W7; cutover owner-gated) | W3 console design record |
| R-W8-1 | Gate battery on the live host: executor cargo leg 2 failures; mix_test leg timed out with 9 failures (see above) | Executor / continuum lanes |
| R-W8-2 | Dialyzer baseline on main: 17 errors (agent-harness files), host CI red at that leg on main-push runs | Agent-harness lane |

## Leverage pass — final state

Attempted at W5, W6 and W7 through custom.cosmo: transport failed while the
host was down mid-flip; recorded each time, no pass claimed. Completed at
this close with the host live (roster + gates above). The W5–W7 records
stand as written — they were true when written.

## Close statement

All eight waves are landed on every surface the programme owns: Task
Continuum registry (parent + #w1–#w8), tracked items (parent
goal_a3ac392368f5 + wave items), Plane (parent + 8 sub-issues), Space task
103, the state file, and the repo's `.planning` records. The programme's
three build waves (W2–W4) landed code; its last three waves found their
substance already landed by sibling programmes and landed as verification,
boundary and census records instead — the counts are what the evidence
shows, and nothing in this record pads them.
