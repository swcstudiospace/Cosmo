# Phase 225: modular-continuum check of the agent loop (225.3)

Requirements ALP-01, ALP-02. Paths are under `cosmo_host/lib/cosmo_host/`, tests
under `cosmo_host/test/`.

## Result

The turn loop records every turn transition. The five transitions that had no
record, rows **G1** to **G5** below, are closed. Every row names a test. Rows that
write to the ledger are proven against the stand-in Databend
(`test/support/test_databend.ex`), which checks the statements sent, not a live
ledger.

## How the loop runs

`Agent.Session` holds one FIFO of actions. A message arrives, `drain/1` runs the
actions until the queue is empty or a write stalls, and the process waits for the
next message. The turn kernel (`Agent.Core`) decides; its frames come back from
`feed/3` as effects (`journal.append`, `model.request`, `tool.execute`,
`tool.interrupt`, `approval.request`, `hook.invoke`, `event.emit`, `turn.end`)
that are queued as actions. There is no polling host loop in the session.

Three places do poll, inside a task, and none of them decides a turn transition:
the Muse adapter waits for its job (`Agent.Provider.Muse.wait/4`), `superpose`
waits for a free child slot (`Tools.Delegate.with_slot/3`, 50 ms), and a guest
keeper waits for Nomad (`Agent.Guests.Keeper.running/3`, `ended/3`, 100 ms).

## Kinds of record

| Kind | What | Durable |
| --- | --- | --- |
| **node** | turn-node operation through `agent/graph.ex`: `open_turn`, `gate`, `answer_gate`, `hold`, `resume`, `land` | with a ledger (`Graph.Harness`, continuum transitions; `land` also seeds `rcpt-turnland-*`). `Graph.Memory` keeps the last 1000 calls in memory |
| **journal** | entry in the session journal (`Journal.Tee`: disk, copied to the ledger by `Journal.Audit`) | yes |
| **receipt** | `continuum_receipts` row, or a learning or forge ledger table row | with a ledger |

Without a ledger, only the journal is durable: goals and schedules
(`Scheduler.Store.Memory`), memory notes, episodes and forge stay in memory or are
refused (`:ledger_disabled`).

A node operation the graph refuses is logged and not retried (`on_node/3`); the
journal is the truth of a turn.

## Turn

| Stage | Code | Record | Proof |
| --- | --- | --- | --- |
| input accepted | `Session.handle_call({:submit,..})`, `record/2` | journal `queued` (acknowledged only after the write) | `agent/recovery_test.exs` "a kill after any append loses no input and repeats no call" |
| preparation: words, plan | `Session.act(:prepare,..)`, `prepared/3`; `Preparation.run/3` | journal `prepared` (with `note` on timeout or crash), `usage` marked `off_turn` | `agent/engine_test.exs` "an operator input is held while it is prepared, a runtime one is not", "a journalled plan is waited for before the input can be planned again", "a restart while planning starts without the plan" |
| open | `Session.act(:maybe_start,..)`, `act(:open_node,..)` | node `open_turn`, journal `turn_start` | `agent/session_test.exs` "a text reply lands the turn" |
| open the kernel | `act({:open_kernel,..})` | none needed: the kernel is rebuilt from the journal. A refusal ends in journal `turn_end` | `agent/session_test.exs` "a turn the kernel refuses does not start again by itself" |
| model request | `effect("model.request",..)`, `ask_model/2`, `model_replied/2` | journal `input` rows before the request; `usage` and `assistant` after the reply. The request in flight is not a state change: a restart asks again | `agent/session_test.exs` "a read call runs and its output reaches the model" |
| model failure | `model_failed/2` | capacity or outage: see the hold row. Otherwise journal `turn_end` with `detail` | `agent/session_test.exs` "a provider error ends the turn and the session lives on"; `agent/engine_test.exs` "an outage past the limit ends the turn" |
| hooks | `effect("hook.invoke",..)`, `Hooks.before_model/2`, `before_tool/3`, `stop/2` | deny: journal `tool_result` "not executed: denied". Stop guard: journal `queued` with `guard`. `before_model` stop: `turn_end` `detail`. Ask: the approval row | `agent/engine_test.exs` "guards rewrite arguments and a deny reason reaches the model", "a stop guard sends the turn on once" |
| **G1** hook rewrites the arguments of an allowed call | `effect("hook.invoke", before_tool)` `decided/4`, then `effect("tool.execute",..)` `started_entry/2` | journal `started` carries `args` for a call a guard rewrote (`agent/session.ex:1138`, `:1295`, `:1424`). The kernel also puts the rewritten arguments in `assistant`, which alone does not say they were rewritten | `agent/engine_test.exs:169` "guards rewrite arguments and a deny reason reaches the model" |
| approval ask | `ask/2`, `act({:ask,..})`, `gate_next/1` | journal `approval`, then node `gate` | `agent/session_test.exs` "an asking call waits for the operator and runs once approved" |
| approval answer | `handle_call({:answer_approval,..})`, `answer_kernel/3` | node `answer_gate`, journal `approval_answer`, written before the call runs | same test; `agent/approvals_test.exs` "denying records the refusal" |
| tool batch | `effect("tool.execute",..)`, `launch/2`, `start_call/3` | journal `started` before the tool runs | `agent/recovery_test.exs` "a kill while the call runs does not run it again" |
| redaction (R29) | `finish_call/4`; `Jobs.slice/3`, `notify/1`; `Workspace.read/4`, `match_lines/3` | a transform, not a transition: only the masked text reaches the journal | `agent/redact_wiring_test.exs` "a printed secret reaches neither journal, provider nor transcript" |
| verification | `gate/1`, `refuse_call/3`, `verify_call/4` | journal `outcome.verify`, copied to `tool_result` | `agent/session_verify_test.exs` "a call records that it was verified", "a result that fails its check is replaced after the call ran", "a verifier that cannot answer runs nothing" |
| tool result | `journal_outcome/5`, `effect("journal.append",..)`, `row/2` | journal `outcome` before the kernel hears it, then `tool_result` | `agent/session_test.exs` "a read call runs and its output reaches the model" |
| steering and interrupt | `submitted/2`, `act({:input,..})`, `effect("tool.interrupt",..)` | journal `queued`, `input`; the stopped call gets `outcome` "interrupted: new input arrived" | `agent/continuum_proof_test.exs:105` "a steering input stops an interruptible call and reaches the model" |
| question | `handle_call({:ask_question,..})`, `{:answer_question,..}` | journal `question`, `answer`, `queued` | `agent/engine_test.exs` "a question ends the turn and its answer arrives as an operator input" |
| mode and plan | `handle_call({:set_mode,..})`, `{:write_plan,..}` | journal `mode`, `plan` | `agent/engine_test.exs` "plan mode refuses changes, tells the model and survives a restart", "the plan is kept and open steps send the turn on once" |
| capacity hold and resume | `park/2`, `handle_info({:capacity_retry,..})`, `stop_capacity_hold/1` | node `hold`, `resume` (no journal entry; a restart asks the model again) | `agent/session_test.exs` "provider capacity holds the turn and retries", "repeated capacity failures hold the node again after each resume" |
| journal or graph stall | `stall/3`, `recovered/1` | node `hold`, `resume`. Nothing is acknowledged to the kernel before it is in the journal | `agent/continuum_proof_test.exs:121` "a stalled journal holds the node, and the turn lands once the write goes through", `agent/continuum_proof_test.exs:139` "an unreachable graph holds the turn before it starts, and it opens later"; the ledger outage: `agent/journal_tee_test.exs` "a ledger outage does not fail a session, and the ledger gets it all later" |
| compaction | `compact/1`, `compacted/3` | journal `summary` and `usage`. A failed or timed-out attempt changes only the in-memory `compact_floor` | `agent/compaction_test.exs` "a long transcript is summarised and later requests carry the summary" |
| cancel | `handle_call(:cancel,..)` | journal `cancel` before the reply, node `answer_gate` for an open gate, then `turn_end`. If the write fails the caller gets `:cancel_not_recorded` and `turn_end` records the end later | `agent/session_test.exs` "cancel stops the running tool and ends the turn", "a restart finishes a cancelled turn without asking the model" |
| end: land | `effect("turn.end",..)`, `act({:close_turn,..})` | journal `turn_end`, then node `land` | `agent/session_test.exs` "a text reply lands the turn" |
| end: hold | same | journal `turn_end`, then node `hold` | `agent/session_test.exs` "a provider error ends the turn and the session lives on" |
| idle stop | `handle_info(:idle_check,..)` | no state change | `agent/session_test.exs` "an idle session stops and is revived by the next call" |
| crash recovery | `recover_turn/2`, `resume_turn/2`, `replay/2`; `Recovery.run/1`; `Reviver` | derived from the journal; what it decides is journalled as above, and node `resume`, `answer_gate`, `land` or `hold` | `agent/session_test.exs` "a killed session restarts from the journal and finishes the turn"; `agent/recovery_test.exs` "boot takes up only the sessions with recent pending work"; `agent/approvals_test.exs` "a pending approval is listed, keeps its id and runs once when approved" |
| turn core lost | `core_lost/1`, `act(:resume_core,..)` | the loss is a process fault; the turn goes on from the journal. After three, journal `turn_end` `kernel_lost` | `agent/core_test.exs` "while the model is asked: takes the turn up again", "every time: the turn ends and the session stays" |
| warden give-up and revive | `Reviver.give_up/4`, `Warden.record/3`, `Warden.revive/2` | journal `gave_up`, `revived` | `agent/recovery_test.exs` "a crash loop is given up durably, and revive brings the session back" |
| **G2** give-up on a corrupt or missing journal | `Reviver.give_up/4` | receipt `agent.gave_up` (`agent/reviver.ex:198`), sent from a task | `agent/recovery_test.exs:294` "a give-up the journal cannot take leaves a receipt" |

## Learning, curator, memory

| Transition | Code | Record | Proof |
| --- | --- | --- | --- |
| turn becomes an episode | `Agent.Learning.record/3`, `close/2`; `Episodes.handle_call({:open,..})`, `({:close,..})` | receipts `learning.episode.open` and `.close`, episode row, `agent.turn` telemetry. Invocations noted before the close are in memory | `agent/learning_test.exs` "a primary turn is recorded as a closed episode with its tool results" (no ledger); `learning/episodes_test.exs` "a close that cannot be written is an error and can be retried"; the receipts: `learning/continuum_writes_test.exs:65` "opening and closing an episode are receipted" |
| outcome and efficacy credit | `Learning.record_outcome/1`, `apply_efficacy/1` | receipt `learning.outcome`, outcome row; efficacy row (overwritten) | `learning/continuum_writes_test.exs:43` "a scored outcome is receipted, stored and credited"; `learning/k11_test.exs` covers outcome evidence, `learning/efficacy_test.exs` the arithmetic |
| session review | `SessionReview.review_episode/2` (close hook) | receipt `learning.session_review` | `learning/continuum_writes_test.exs:90` "a session review is receipted on its episode"; `learning/session_review_test.exs` covers the decision |
| lesson mint | `Lessons.mint/1`, `review_episode/2`; `Tools.Memory.lesson_mint/2` | lesson and link rows, receipts `learning.lesson.minted`, `.forwarding` | `learning/continuum_writes_test.exs:102` "a minted lesson writes its row, links and both receipts" |
| review session every N turns | `Agent.Learning.review/4` | its own journal. The turn counter is in memory and restarts at zero | `agent/learning_test.exs` "the Nth primary turn opens exactly one bounded review" |
| memory note | `Agent.Memory.handle_call({:write,..})`, `persist/2` | receipt `rcpt-memory-<store>` (latest version); the call itself is in the journal, after approval | `agent/memory_test.exs` "memory writes wait for approval and say which session made them"; the receipt: `learning/continuum_writes_test.exs:77` "a memory note is the latest receipt of its store" |
| curator run | `Curator.handle_info(:curate,..)`, `record_run/1` | store record `curator/last-run` | `agent/continuum_proof_test.exs:153` "a curator run is recorded before it proposes anything" |
| curator proposes retirement | `Curator.curate/2`, `Forge.retire/2` | forge `retire` node: activate, gate | `agent/curator_test.exs` "proposes poor and long-unused artefacts, and leaves the rest" (stubbed retire); the gate: `forge/integrity_test.exs:358` "a retirement is proposed at the gate and leaves the artefact in place" |

## Goals and schedules

| Transition | Code | Record | Proof |
| --- | --- | --- | --- |
| goal set, clear | `Goals.handle_call` | store record `goals/<session>` | `agent/goals_test.exs` "wait schedules the reminder and clearing removes it" |
| goal verdict, stop, pause | `Goals.judge/3`, `act/3`, `stop/4`, `keep/2` | store record; a reminder is journal `queued` | `agent/goals_test.exs` "continue submits a reminder and done stops", "the turn budget stops the loop", "three unreadable verdicts pause the goal" |
| **G3** goal progress or schedule result the store refuses | `Goals.keep/2`, `Scheduler.record_result/3` | receipt `agent.store` (`agent/goals.ex:408`, `agent/scheduler.ex:353`). The value stays in memory and the next write stores it; no timer | `agent/goals_test.exs:102` "progress the store refuses is kept and leaves a receipt"; `agent/scheduler_test.exs:98` "a result the store refuses leaves a receipt" |
| schedule add, pause, resume, remove | `Scheduler.handle_call` | store record `schedules/<id>` (overwritten) | `agent/scheduler_test.exs` "a one-shot fires once, also across a restart" |
| schedule fires | `Scheduler.fire/3`, `record_result/3` | claim written before the submit, with the instant and missed count; then journal `queued` | `agent/scheduler_test.exs` "missed heartbeats collapse into one catch-up and no instant repeats", "a heartbeat waits while an input is already queued" |

## Tooling: child sessions, jobs, guests

| Transition | Code | Record | Proof |
| --- | --- | --- | --- |
| delegate | `Tools.Delegate.run_child/3` | the child's journal (`session` with `parent`, then its turns); the parent's `started` and `outcome` | `agent/delegate_test.exs` "returns the child's final answer", "reports why the child failed" |
| child cancelled with its waiter | `Delegate.watch/1` | the child's journal `cancel` | `agent/delegate_test.exs` "refuses a fifth running child and cancels children whose waiter dies" |
| superpose | `Tools.Superpose.run/2` | as delegate, one child journal per candidate and judge | `agent/superpose_test.exs` "returns the judge's winner, the scores and the other candidates" |
| job start, wait, kill by tool | `Jobs.start/4`, `wait/3`, `kill/2` | the parent's `started` and `outcome` | `agent/jobs_test.exs` "a job belongs to its session, is capped at eight and can be killed" |
| job ends by itself or at its timeout | `Jobs.maybe_finish/2`, `notify/1` | journal `queued` (runtime continuation) | `agent/jobs_test.exs` "the end of a background job reaches its session" |
| **G4** job killed with its session or the runner, or its result not delivered | `Jobs.end_session/2` (session crash, child turn end), `terminate/2`, `submit/4` | receipt `agent.job` (`agent/jobs.ex:712`, `:547`, `:809`). A host that is itself killed runs none of these: the `started` job id is what is left | `agent/jobs_test.exs:275` "a job killed with its session leaves a receipt", `:292` "a result with no session to take it leaves a receipt"; the `terminate/2` receipt: `agent/continuum_proof_test.exs:172` "a running job stopped with the job runner leaves a receipt" |
| **G5** guest dispatched, discarded, work tree emptied | `Guests.Keeper.job/1`, `empty_and_end/1`; `Guests.Reaper` | receipt `agent.guest` (`agent/guests/keeper.ex:167` dispatch, `:241` discard, `:242` failed discard), correlated `guest/<key>`. A guest that ended by itself is not discarded and has no discard receipt | `agent/guests_test.exs:298` "a dispatch and a discard leave receipts" |

## Suggestions

| Transition | Code | Record | Proof |
| --- | --- | --- | --- |
| gap detected | `Learning.Suggest.on_episode_open/1`, `on_episode_close/1`, `raise_for_episode/2` | suggestion graph, receipts `learning.inventory_snapshot` and `learning.suggestion`, outcome, node propose, activate, land | `learning/suggest_test.exs` covers detection; raising with a ledger: `learning/continuum_writes_test.exs:126` "a gap is raised as a landed suggestion, and its forge proposal is driven and noted" |
| suggestion to forge proposal | `Suggest.to_forge_proposal/1` | receipt `learning.suggestion.forge_proposal`. No caller in the host: it is an operator call through `Learning.suggestion_to_forge_proposal/1` | `learning/continuum_writes_test.exs:126` "a gap is raised as a landed suggestion, and its forge proposal is driven and noted" |
| forge propose (also from the session review and the `forge_propose` tool) | `Forge.propose_job/2` | receipts `learning.forge.spec`, `.validate` (or `.propose` refused), stage nodes, outcome or gate | `forge/forge_test.exs` "a valid job stops at the disabled ledger in the test env (nothing is forged silently)"; with a ledger: `learning/continuum_writes_test.exs:126` "a gap is raised as a landed suggestion, and its forge proposal is driven and noted"; refused: `learning/continuum_writes_test.exs:161` "a malformed forge job is refused on the ledger" |
| forge write, keep, discard, verify | `Forge.write/3`, `keep/2`, `discard/2`, `verify/2` | receipts `learning.forge.artefact`, `.run`, `.verify`, run rows, nodes | `forge/integrity_test.exs` "staged bytes cannot be rewritten once verify has landed", "discard cannot reset the staged bytes while they are being judged" |
| forge register, promote, retire | `Forge.register/2`, `register_answer/3`, `promote/2`, `promote_answer/3`, `retire_answer/3` | gate node, gate outcome, registry and efficacy rows, node `land` or `hold` | `forge/integrity_test.exs` "register refuses bytes that differ from the verified candidate", "a stale promote approval does not bring back a retired tool" |

## Timers

| Timer | Where | Drives |
| --- | --- | --- |
| `:idle_check` | `Session` | idle stop |
| `{:prepare_timeout,..}` | `Session` | `prepared` without a plan |
| `{:compaction_timeout,..}` (35 min) | `Session` | abandon the summary |
| `{:capacity_retry,..}` | `Session` | resume the node, ask the model |
| `:retry` | `Session` | retry the stalled write |
| tool `timeout_ms` | `Tools.run/4` | `outcome` "timed out" |
| `{:job_timeout,..}`, `{:wait_expired,..}`, `{:drained,..}`, submit backoff | `Jobs` | job end; answer a waiter; close the error stream; deliver the result |
| `{:revive,..}`, `{:give_up,..}`, `{:stable,..}` | `Reviver` | revival, `gave_up`, reset of the crash count |
| recovery pacing and backoff | `Recovery` | take up the next session |
| `{:retry,..}`, `{:catch_up,..}` | `Journal.Audit` | copy the journal to the ledger |
| `:due` | `Scheduler` | schedule fires |
| `:load` | `Scheduler`, `Goals` | read the store again |
| `{:judge_timeout,..}`, `{:judge_retry,..}` | `Goals` | verdict, or ask again |
| `:curate` (weekly) | `Curator` | run and retire proposals |
| `:idle_check`, `:sweep`, `{:silent,..}` | `Guests` keeper, reaper, client | discard an idle guest; adopt one; kill a silent request |
| provider poll, planning retry | `Provider.Muse`, `Planning` | the reply of a request already made |
| `:start` backoff | `application.ex` continuum tree | restart the tree; no session state |

## Open rows

None. G1 to G5 are closed above. The receipts are `CosmoHost.Telemetry` records
(`record_later/4`, `telemetry.ex:45`), so like every receipt they are durable only
with a ledger.
