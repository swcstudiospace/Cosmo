<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel/src/turn","sourcesHash":"542d78775fc591151c03d69dc222144bf48e8519771ce96a30761c0626c5d6bf","sourceSha":"6f1bd2707f04a6300d4ab670a986961aae9d59ff","sources":["cosmo_host/native/cosmo_kernel/src/turn/edit.rs","cosmo_host/native/cosmo_kernel/src/turn/mod.rs","cosmo_host/native/cosmo_kernel/src/turn/policy.rs","cosmo_host/native/cosmo_kernel/src/turn/types.rs"]} -->
# cosmo_host/native/cosmo_kernel/src/turn

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a pure state machine for one turn: it admits queued inputs, requests model replies, gates and sequences tool calls, and ends the turn by emitting effects for a host to carry out.

## Interface

- `cosmo_host/native/cosmo_kernel/src/turn/mod.rs` exports `Machine`, `MAX_QUEUE` (256), and `MAX_ARGS` (524288). `Machine::new()` creates a machine in `Phase::New`; `Machine::step(Event) -> Vec<​Effect>` is the sole mutating entry point, dispatching to one private handler per phase and draining accumulated effects in order.
- It re-exports all of `cosmo_host/native/cosmo_kernel/src/turn/types.rs`: `Config`, `Tool`, `Call`, `Args`, `Input`, `Unfinished`, the enums `Lane`, `Source`, `Class`, `Mode`, `Decision`, `Event`, `Reason`, `Why` (status), `Status`, `Row`, `Point`, `Refusal`, and `Effect`. `Reason::name()`, `Why::name()`, and `Refusal::name()` give closed wire names.
- `cosmo_host/native/cosmo_kernel/src/turn/policy.rs` exports `resolve(Class, Option<​Decision>, Mode) -> Decision`; only `Machine::verdict` calls it in the shown code.
- `cosmo_host/native/cosmo_kernel/src/turn/edit.rs` exports `check(total, shown, edits) -> Verdict`, plus `Span`, `Why`, `Verdict`, `MAX_EDITS` (256), and `MAX_SHOWN` (4096). Nothing in the shown files calls `check`.

## Contracts

- Events out of phase produce `Effect::Refused(Refusal)` and leave the phase unchanged: `NotOpen`, `AlreadyOpen`, `TurnOver`, `Unexpected`, `UnknownCall`, `WrongAck`, `QueueFull`. `JournalAck` must match the outstanding journal sequence number `n`, or it is refused and journaling continues.
- `Effect::Journal` precedes anything depending on its rows; the continuation (`Then::Model`, `Tools`, `AfterStep`, `End`, `Wait`, `Resume`) fires only on the matching ack. A queued `Cancel` during journaling is latched in `cancelled` and acted on at the ack.
- The input queue holds at most `MAX_QUEUE` entries; enqueueing an existing `id` replaces it in place at the tail, and a full queue refuses a new `id` without touching existing entries. Waves are admitted in the order `Now` (`Steering`/`Aside`), then `FollowUp`, then `Continuation`; an `Operator`-sourced admission or mode change clears repeated-batch tracking.
- Limits enforced in code: `model_calls >= config.max_model_calls` ends with `IterationLimit`; 3 consecutive length-cut replies end with `OutputLimit`; 2 empty replies end with `IncompleteResponse`; a batch identical (name plus whitespace-compacted args, whitespace inside quotes preserved) to the previous one twice in a row marks waiting calls `NotExecuted(Repeated)`. A hook arg rewrite that would push total batch args past `MAX_ARGS` marks that call `NotExecuted(BadArguments)` instead.
- `plan` settles calls that can never run before journaling: duplicate ids (`BadArguments`), unknown tools (`UnknownTool`), and all calls of a cut reply (`ReplyCut`). `commit` then settles `Repeated`, missing required arg keys (`BadArguments`), and policy `Deny` (`Denied`). Results are journalled in call order via `add_results`; unsettled slots report `NotExecuted(Cancelled)` if never started or `MayHaveHadEffects` if `Running`/`Interrupting`.
- `run` starts one segment at a time: consecutive `Read` calls may start together; a non-read call, an `ends_turn` call, or an `Ask` verdict closes the segment. `launch` holds `Ready` calls while any call is `Asking`. Once an `ends_turn` call has `Status::Ok`, remaining waiting calls become `NotExecuted(Skipped)` and the turn ends `TextResponse` after results are journalled. Approvals and execution re-check the current verdict, so a mode change after journaling can still deny a call.
- A turn never ends directly on a result row: when `on_result` is set, `end` first journals `Row::Note` and ends only after its ack. `TurnEnd` reports ids of queued inputs never admitted.
- In `policy.rs`: `Mode::Plan` denies every non-`Read` class. Otherwise the host declaration holds, defaulting to `Allow` for `Read`, `Ask` for `Write`/`Execute`, and `Deny` for `External`; a declared `Allow` for `External` is downgraded to `Ask`.
- In `edit.rs`, `check` refuses with the zero-based edit index and faulting line: empty edits (`NoEdits`), over-limit inputs (`TooMany`), `start > end` or `end > total` (`OutOfRange`), `edit.start <​ last.end` or two insertions at the same position (`Overlap`), and the first replaced line not covered by the union of shown runs (`Unseen`). Insertions anchor on the preceding line, or line 0 at the file start, and always pass in an empty file. Shown runs are sorted by start on a copy if not already sorted; overlapping and touching runs both count as coverage.

## Connections

- `policy.rs` depends only on `Class`, `Decision`, and `Mode` from `types.rs`. `edit.rs` depends only on `std` (`Cow`, sorting). `mod.rs` depends on `policy::resolve` and the `types.rs` vocabulary; it performs no IO itself, delegating journaling, model requests, tool execution, interruption, approvals, and hooks to the host through `Effect` and receiving outcomes back as `Event`. Internal state (`Slot`/`State`, `Phase`, `Then`, `Wave`, `Asked`) is private.

## Review notes

- Check any `Phase` or `Then` change against every arm of `on`, `ack`, and `cancel`: several phases share handlers, and `cancel` behaves differently in `Journalling`, `Preparing`, and `Tools`.
- Segment logic spans `run`, `launch`, `advance`, `interrupt`, and `turn_tool_ran`; changing one affects batching, approval gating, and which later calls get `Skipped`. Only `Read` calls that are also `interruptible` are interrupted.
- Hook handling keys `before_tool` results to the exact call id at `Preparing.at`; a mismatched or late id is refused rather than applied to the next call.
- `fits` checks only that required key names are present in `Args.keys`; arg content is otherwise passed through unchanged except for hook rewrites.
- `edit.rs` decides purely from line numbers; splicing and text matching live elsewhere and are not shown here.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_kernel/src/turn/edit.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/mod.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/policy.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/types.rs`
