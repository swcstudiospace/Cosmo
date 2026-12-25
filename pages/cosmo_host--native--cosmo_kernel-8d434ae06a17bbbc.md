<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel","sourcesHash":"2100defa341f9e0f09764f04edacb28315c8d6ce85f71c0b118a4fd839b3ea90","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs","cosmo_host/native/cosmo_kernel/src/turn/edit.rs","cosmo_host/native/cosmo_kernel/src/turn/mod.rs","cosmo_host/native/cosmo_kernel/src/turn/types.rs"]} -->
# cosmo_host/native/cosmo_kernel

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust implementation of the Cosmo kernel as pure state machines plus two framed stdio port processes that expose them.

## Interface

`cosmo_host/native/cosmo_kernel/src/lib.rs` forbids unsafe code and exports `VERSION`, `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, and `turn`; `json` remains private. `cosmo_host/native/cosmo_kernel/src/frame.rs` exports `MAX_FRAME` (1,048,576), `Incoming`, `read_frame`, and `write_frame`, used by both binaries and re-exported as `MAX_FRAME` by `protocol`. `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs` loops `Machines::handle` from `cosmo_host/native/cosmo_kernel/src/kernel_port.rs` over frames, one JSON reply per request. `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs` loops `Session::handle` from `cosmo_host/native/cosmo_kernel/src/protocol.rs`, dispatching on `Answer::Echo|Reply|Fatal`. Direct machine APIs are `phase::step(State, Event, Origin, bool) -> Step`, `Cycle::step(Event) -> bool` in `cosmo_host/native/cosmo_kernel/src/cycle.rs`, `Machine::step(Event) -> Vec<​Effect>` in `cosmo_host/native/cosmo_kernel/src/turn/mod.rs`, and `edit::check` in `cosmo_host/native/cosmo_kernel/src/turn/edit.rs`. Wire names come from `State::name`, `Stage::name`, `Reason::name`, `Why::name`, and `Refusal::name` in the respective files.

## Contracts

Framing is a 4-byte big-endian length prefix; `read_frame` returns `Done` only on EOF before any prefix byte, `Truncated` on partial prefix/payload or read error, and `TooLarge` when the announced length exceeds `MAX_FRAME`, without reading the payload. `write_frame` errors on length conversion or write/flush failure. Both binaries exit 2 on `Truncated`, 3 on `TooLarge`, and 5 on output error; the turn port also exits 4 when `Session` returns `Fatal`, while the kernel port writes `FRAME_TOO_LARGE` before exiting 3 and the turn port writes a `frame_too_large` error frame.

`cosmo_host/native/cosmo_kernel/src/phase.rs` accepts only the transitions coded in `step`: `Proposed->Active`, `Active->Gated/Landed/Held`, `Gated->Active/Held`, `Held->Active/Gated/Proposed`. `Land` requires `evidence == true`; `Hold`/`Block` from `Active` or `Gated` records `Origin`, and `Resume` restores `Gated` only for `Origin::Gated`, otherwise `Active`. Refused steps return the input state and origin with `accepted: false`.

`cosmo_host/native/cosmo_kernel/src/cycle.rs` opens with 3..=9 branches only from `Observe`, or from `Reflect` when `deadlocked()` (all marks `Vetoed`) and `retries <​ 3`. `Score` requires `Reflect`, an `Unscored` branch, and marks ≤1000; `truth <​ 920` or `power_veto` vetoes, otherwise the score is `(truth*50 + beauty*25 + power*25)/100`. `CollapseChoice` requires an `Alive` branch; `CollapseSurge` requires exactly one `Alive` score >920. `Emit` and `Archive` each advance one stage. Refused events return `false`.

`cosmo_host/native/cosmo_kernel/src/json.rs` rejects non-UTF-8, nesting deeper than 64, and unpaired `\u` surrogates before delegating to `serde_json`; helpers expose raw members in order, array items up to a bound, and strict flag/unsigned/text extraction. `cosmo_host/native/cosmo_kernel/src/kernel_port.rs` rejects invalid JSON, non-objects, escaped keys, and duplicate known keys with fixed `{"error":"..."}` strings; unknown keys are ignored. `RESET` resets only the addressed machine and replies `accepted:true`.

`cosmo_host/native/cosmo_kernel/src/protocol.rs` requires envelope version 1, checks version before shape, and binds `run` on the first `Open`; other-run frames get `wrong_run` except `edit.check`, which is answered without touching the turn. Non-fatal rejections return one `error` frame via `Answer::Reply`; oversized payloads, unsupported versions, and oversized generated frames return `Fatal`, with `seq` rolled back when generated frames are dropped. `Session::frame` allocates sequence numbers with saturating increment.

`cosmo_host/native/cosmo_kernel/src/turn/mod.rs` refuses events in the wrong phase with `Effect::Refused` and preserves the phase. Queue capacity is 256 with same-id replacement; model calls are capped by `Config::max_model_calls`; empty replies allow 2 nudges, length-cut replies end after 3 cuts, and a repeated batch is blocked at 2 repeats. Effects that depend on journalled rows are emitted only after the matching `JournalAck`. In `cosmo_host/native/cosmo_kernel/src/turn/edit.rs`, edits must be non-empty, ≤256 parts, in-range, non-overlapping, ordered, and contained in a single shown span; insertions anchor on the preceding line except in an empty file.

## Connections

The binaries depend only on `std::io`/`ExitCode` plus `frame` and their respective handlers. `kernel_port` depends on `cycle`, `phase`, `json`, and `serde_json::RawValue`. `protocol` depends on `json`, `frame::MAX_FRAME`, `turn` types, and `turn::edit`. `turn/mod.rs` depends on `turn/types.rs` and `turn/edit.rs`; `cycle`, `phase`, and `edit` have no IO dependencies in the shown code.

## Review notes

Check any change to wire names, numeric limits, exit codes, or reply field order/shape against callers of both ports. Verify refused phase/cycle/turn events leave state, queue, counters, and `seq` unchanged except where code explicitly mutates them. Exercise duplicate, escaped, unknown, and missing keys; partial frames at prefix and payload boundaries; exactly `MAX_FRAME` and `MAX_FRAME + 1`; wrong-run and wrong-ack frames; journal-ack gating before tool execution; approval, interruption, cancel, and `ends_turn` segmentation; and surge, deadlock-retry, and edit-span edge cases.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs`
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs`
- `cosmo_host/native/cosmo_kernel/src/cycle.rs`
- `cosmo_host/native/cosmo_kernel/src/frame.rs`
- `cosmo_host/native/cosmo_kernel/src/json.rs`
- `cosmo_host/native/cosmo_kernel/src/kernel_port.rs`
- `cosmo_host/native/cosmo_kernel/src/lib.rs`
- `cosmo_host/native/cosmo_kernel/src/phase.rs`
- `cosmo_host/native/cosmo_kernel/src/protocol.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/edit.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/mod.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/types.rs`
