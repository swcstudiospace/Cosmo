<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel","sourcesHash":"84c06d4d1e8d04d09337f81caee4078e5ffbae961b19b49108078823d21e0cfe","sourceSha":"fb7658f0d55e25779bd9aa60ea7d360c21966d9f","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs","cosmo_host/native/cosmo_kernel/src/turn/edit.rs","cosmo_host/native/cosmo_kernel/src/turn/mod.rs","cosmo_host/native/cosmo_kernel/src/turn/policy.rs","cosmo_host/native/cosmo_kernel/src/turn/types.rs"]} -->
# cosmo_host/native/cosmo_kernel

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module implements the Cosmo kernel's phase, cycle, and turn state machines plus the framed JSON port processes that expose them.

## Interface

- `cosmo_host/native/cosmo_kernel/src/lib.rs` exports `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, `turn`, and `VERSION`; `json` is crate-private.
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs`: `main` loops `read_frame` → `Machines::handle` → `write_frame` over locked stdin/stdout.
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs`: `main` loops `read_frame` → `Session::handle`, then writes `Answer::Echo|Reply|Fatal|TooLarge` variants.
- `cosmo_host/native/cosmo_kernel/src/frame.rs`: `read_frame`, `write_frame`, `Incoming::{Payload, Done, Truncated, TooLarge}`, and `MAX_FRAME`.
- `cosmo_host/native/cosmo_kernel/src/cycle.rs`: `Cycle::{new, step, stage, chosen, retries, deadlocked}`, `Stage`, `Event`, and branch/retry bounds.
- `cosmo_host/native/cosmo_kernel/src/phase.rs`: `State`, `Event`, `Origin`, `Step`, `step`, and wire-name conversions.
- `cosmo_host/native/cosmo_kernel/src/kernel_port.rs`: `Machines::{default, handle}` and `FRAME_TOO_LARGE`.
- `cosmo_host/native/cosmo_kernel/src/protocol.rs`: `Session::{new, handle, error}`, `Answer`, `Reason`, and protocol limits.
- `cosmo_host/native/cosmo_kernel/src/turn/mod.rs`: `Machine::{new, step}` returning ordered `Effect` values; `cosmo_host/native/cosmo_kernel/src/turn/edit.rs` exports `check`, `Span`, `Verdict`, `Why`; `cosmo_host/native/cosmo_kernel/src/turn/policy.rs` exports `resolve`; `cosmo_host/native/cosmo_kernel/src/turn/types.rs` defines the turn event/effect vocabulary.

## Contracts

- Framing in `frame.rs` is a 4-byte big-endian length followed by that many bytes; announced lengths above `MAX_FRAME` (1,048,576) yield `TooLarge`, clean EOF between frames yields `Done`, and EOF or read error inside a frame yields `Truncated`.
- Both binaries return exit 2 on `Truncated`, 3 on `TooLarge`, and 5 on output write failure; `cosmo_turn_port.rs` also returns 4 on `Answer::Fatal`, and both write a final error frame on `TooLarge` while ignoring that write's result.
- `phase::step` returns `accepted: false` with unchanged state/origin for unlisted transitions; `Land` requires `Active` plus `evidence`, and `Resume` from `Held` returns to `Gated` only when `origin` is `Gated`.
- `Cycle::step` returns `false` without the listed mutation on refusal: `Open` requires 3–9 branches, re-`Open` in `Reflect` requires deadlock and fewer than 3 retries, `Score` requires `Reflect`, an unscored branch, and marks ≤ 1000, scoring vetoes truth <​ 920 or `power_veto` and otherwise stores `(truth*50 + beauty*25 + power*25) / 100`, and collapse requires a live branch or exactly one live branch scoring > 920.
- `json.rs` rejects invalid UTF-8/JSON, nesting deeper than 64, and unpaired `\u` surrogates before delegating to `serde_json`; `text` rejects strings containing backslashes and `unsigned` accepts only ASCII digits.
- `protocol.rs` requires envelope members `v`, `seq`, `type`, `run_id`, `body`, checking version before shape completeness; a non-1 version is `Fatal`, unknown types and invalid bodies produce single error frames, the first `Open` binds `run_id`, and an oversized generated frame rolls `Session::seq` back before returning `TooLarge`.
- `turn::Machine::step` emits `Effect::Refused` and preserves phase for events invalid in the current phase, gates post-journal work on matching `JournalAck::n`, caps the queue at 256, ends repeated empty replies after 2 nudges, cut replies after 3 cuts, and repeated batches after 2 repeats; `policy::resolve` denies non-`Read` tools in `Plan` mode and downgrades `External` `Allow` to `Ask`; `edit::check` refuses empty edits, out-of-range or overlapping spans, and spans whose replaced lines are not all inside `shown`.

## Connections

- The binaries depend only on `frame` plus `kernel_port` or `protocol` respectively, and on `std::io` and `std::process::ExitCode`.
- `kernel_port` depends on `cycle`, `phase`, and `json`; `protocol` depends on `frame::MAX_FRAME`, `json`, `turn`, and `turn::edit`; `turn/mod.rs` depends on its `types` and `policy` submodules.
- All parsing modules depend on `serde_json` raw values; the state-machine files use only `std` collections and formatting.

## Review notes

- Check wire strings in `State::name`, `Stage::name`, `Event::from_name`, `Reason`, `Why`, and `Refusal` against frame bodies whenever variants change.
- Check exit-code constants and the final-write-ignores-error behaviour in both binaries after any `Incoming` or `Answer` change.
- Check limit constants together: `MAX_FRAME`, `MAX_DELTA`, `MAX_ARGS`, `MAX_CALLS`, `MAX_LIST`, and `Session::seq` rollback interact to bound emitted frames.
- Check duplicate/escaped-key handling through `json::all_members`, `json::members`, and `kernel_port::request` for any new field, and queue/run binding after any `protocol::envelope` or `Session::event` change.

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
- `cosmo_host/native/cosmo_kernel/src/turn/policy.rs`
- `cosmo_host/native/cosmo_kernel/src/turn/types.rs`
