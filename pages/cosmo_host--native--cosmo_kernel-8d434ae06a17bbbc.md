<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel","sourcesHash":"d9430a0de3a2573dff3e0e0cb01d94714463498a0fff75771e4d9d484df77914","sourceSha":"345961b1ec4c44c833b9463390ff035c2779c0fe","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs","cosmo_host/native/cosmo_kernel/src/turn/edit.rs","cosmo_host/native/cosmo_kernel/src/turn/mod.rs","cosmo_host/native/cosmo_kernel/src/turn/policy.rs","cosmo_host/native/cosmo_kernel/src/turn/types.rs","cosmo_host/native/cosmo_kernel/src/verify/evidence.rs","cosmo_host/native/cosmo_kernel/src/verify/mod.rs","cosmo_host/native/cosmo_kernel/src/verify/skill.rs","cosmo_host/native/cosmo_kernel/src/verify/tool.rs"]} -->
# cosmo_host/native/cosmo_kernel

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This crate provides pure phase, cycle, and turn state machines plus verifiers, exposed to a host as framed JSON over stdin/stdout by three port processes.

## Interface

- `cosmo_host/native/cosmo_kernel/src/lib.rs` exports `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, `turn`, `verify`, and `VERSION`; `json` is crate-private.
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs` drives `kernel_port::Machines::handle` per frame; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs` drives `protocol::Session::handle` and `Session::error`; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs` drives `verify::handle` with `verify::MAX_FRAME`.
- `cosmo_host/native/cosmo_kernel/src/frame.rs` exports `MAX_FRAME`, `Incoming`, `read_frame`, `read_frame_within`, and `write_frame`, used by all three binaries.
- `cosmo_host/native/cosmo_kernel/src/phase.rs` exports `State`, `Event`, `Origin`, `Step`, and `step`. `cosmo_host/native/cosmo_kernel/src/cycle.rs` exports `Stage`, `Event`, `Cycle::{new,stage,chosen,retries,deadlocked,step}`, `MIN_BRANCHES`, `MAX_BRANCHES`, and `MAX_RETRIES`.
- `cosmo_host/native/cosmo_kernel/src/turn/mod.rs` exports `Machine::{new,step}` and re-exports types from `cosmo_host/native/cosmo_kernel/src/turn/types.rs`; `cosmo_host/native/cosmo_kernel/src/turn/edit.rs` exports `Span`, `Why`, `Verdict`, and `check`; `cosmo_host/native/cosmo_kernel/src/turn/policy.rs` exports `resolve`.
- `cosmo_host/native/cosmo_kernel/src/protocol.rs` exports `Session`, `Answer`, `Reason`, and limit constants; it calls `Machine::step` and `edit::check`. `cosmo_host/native/cosmo_kernel/src/verify/mod.rs` exports `MAX_FRAME` and stateless `handle`; `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs` exports `sha256_hex`, `Delivery`, and `Verdict`.

## Contracts

- Frames in `cosmo_host/native/cosmo_kernel/src/frame.rs` are a 4-byte big-endian length plus payload. `read_frame_within` returns `Done` only on EOF before any prefix byte, `Truncated` on partial prefix/payload or read error, and `TooLarge` when the announced length exceeds the limit or `u32` conversion. `write_frame` rejects lengths not fitting `u32` and flushes after writing.
- Binaries return exit `2` on `Truncated`, `3` on `TooLarge`, and `5` on output write failure; `cosmo_turn_port.rs` also returns `4` on `Answer::Fatal`. On `TooLarge`, `cosmo_kernel_port.rs` and `cosmo_verify_port.rs` attempt to write `FRAME_TOO_LARGE` before exiting.
- `cosmo_host/native/cosmo_kernel/src/phase.rs:step` returns `accepted:false` with unchanged `state` and `origin` for unmatched pairs; `Land` requires `Active` plus `evidence:true`. `cosmo_host/native/cosmo_kernel/src/cycle.rs:Cycle::step` returns `false` for out-of-stage events, branch counts outside `3..=9`, marks above `1000`, re-scoring a scored branch, or collapse without a live chosen branch. Scoring vetoes when `truth <​ 920` or `power_veto` is set.
- `cosmo_host/native/cosmo_kernel/src/json.rs:parse` rejects invalid UTF-8, nesting deeper than 64, and unpaired surrogates before delegating to `serde_json`. Helpers reject duplicate keys in `members`, non-digit or overflowing values in `unsigned`, and backslash-containing values in `text`.
- `cosmo_host/native/cosmo_kernel/src/protocol.rs` rejects payloads over `MAX_FRAME`, requires envelope version `1`, and maps version mismatch to `Answer::Fatal`, oversized generated frames to `Answer::TooLarge` with `seq` restored to its pre-event value, and other rejections to a single `error` reply. `edit.check` is answered without stepping the turn machine.
- `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs:Delivery::verdict` verifies exact delivery when `output_len <​= cap`; otherwise it requires `delivered` to equal a UTF-8-boundary prefix of `output` plus `marker`. Verifiers in `cosmo_host/native/cosmo_kernel/src/verify/tool.rs` and `cosmo_host/native/cosmo_kernel/src/verify/skill.rs` return the first failing reason string.

## Connections

- Binaries depend only on `std::io`, `std::process::ExitCode`, `frame`, and their respective handler module.
- `cosmo_host/native/cosmo_kernel/src/kernel_port.rs` depends on `cycle`, `phase`, and `json`. `cosmo_host/native/cosmo_kernel/src/protocol.rs` depends on `json`, `turn` types, and `turn::edit`. `cosmo_host/native/cosmo_kernel/src/turn/mod.rs` depends on `turn::policy` and `turn::types`.
- `cosmo_host/native/cosmo_kernel/src/json.rs` depends on `serde` and `serde_json::value::RawValue`. `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs` additionally depends on `sha2`. No module shown performs IO except `frame.rs` and the three binaries.

## Review notes

- Check wire names, numeric limits, and reply field order in `kernel_port.rs`, `protocol.rs`, and `verify/mod.rs` together, since replies are built by string formatting.
- Check any change to `frame.rs` limits against `protocol::MAX_DELTA`, `turn::MAX_ARGS`, and `verify::MAX_FRAME`, and confirm `TooLarge` still terminates the process.
- Check new events against every dispatch site: `phase::Event::from_name`, `kernel_port::cycle_event`, `protocol::read_body`, and `turn::Machine::on`.
- Check duplicate-key, escaped-key, and duplicate-id handling in `json.rs`, `protocol.rs`, and `verify/evidence.rs`, which implement object reading separately.
- Check `Session::seq` allocation in `protocol.rs` when adding effects, especially the rollback path for oversized frames.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs`
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs`
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs`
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
- `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/mod.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/skill.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/tool.rs`
