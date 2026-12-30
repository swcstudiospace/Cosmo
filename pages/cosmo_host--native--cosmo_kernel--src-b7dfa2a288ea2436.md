<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel/src","sourcesHash":"5d9f08868dec68c6684b7dc388f8b19fe57944d5a557b142eedc3715005ca71a","sourceSha":"a014f489f2b4264a7c574e51b335cd87b0fc743a","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs"]} -->
# cosmo_host/native/cosmo_kernel/src

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module implements the Rust kernel's pure state machines, strict JSON and framing helpers, protocol translation, and stdin/stdout port processes that expose them.

## Interface

The crate root in `cosmo_host/native/cosmo_kernel/src/lib.rs` exports `VERSION` and modules `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, `turn`, and `verify`; `json` is crate-private. It also forbids unsafe code.

`cosmo_host/native/cosmo_kernel/src/frame.rs` exports `MAX_FRAME`, `Incoming`, `read_frame`, `read_frame_within`, and `write_frame`. `cosmo_host/native/cosmo_kernel/src/cycle.rs` exports `Cycle`, `Event`, `Stage`, `MIN_BRANCHES`, `MAX_BRANCHES`, and `MAX_RETRIES`. `cosmo_host/native/cosmo_kernel/src/phase.rs` exports `State`, `Event`, `Origin`, `Step`, and the free function `step`. `cosmo_host/native/cosmo_kernel/src/kernel_port.rs` exports stateful `Machines::handle` and `FRAME_TOO_LARGE`. `cosmo_host/native/cosmo_kernel/src/protocol.rs` exports `Session::new`, `Session::handle`, `Session::error`, `Answer`, `Reason`, and size/version constants.

Four binaries loop over framed stdin and write framed stdout: `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs` calls `Machines::handle`, `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs` calls `Session::handle`, `cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs` calls `verify::handle`, and `cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs` calls `verify::distro_handle`.

## Contracts

Frames are a 4-byte big-endian length followed by that many bytes. `read_frame_within` returns `Done` only for EOF before a prefix, `Truncated` for EOF or read error inside a prefix or payload, and `TooLarge` when the announced length exceeds the supplied limit; it does not read that payload. `write_frame` rejects lengths not representable as `u32`, then writes, then flushes.

The port binaries return success on `Done`, `2` on `Truncated`, `3` on `TooLarge`, and `5` when writing a normal reply fails. On `TooLarge` they attempt one error frame and ignore its write result. The turn port additionally returns `4` for `Answer::Fatal`; `Answer::Echo` resends the payload, `Reply` sends frames in order, and `TooLarge` exits `3`.

In `cosmo_host/native/cosmo_kernel/src/cycle.rs`, a refused `step` returns `false`. `Open` requires 3–9 branches; reopening from `Reflect` requires every mark `Vetoed` and fewer than 3 retries. `Score` requires `Reflect`, an unscored branch, and marks at most 1000; truth below 920 or `power_veto` vetoes, otherwise the score is `(truth*50 + beauty*25 + power*25)/100`. Collapse requires a live chosen branch, or exactly one live score above 920 for surge. `Emit` and `Archive` each require the immediately preceding stage.

In `cosmo_host/native/cosmo_kernel/src/phase.rs`, `step` returns the input state and origin with `accepted:false` for unmatched pairs. `Land` requires `Active` plus `evidence:true`. Holds, blocks, stops, and dormancy record an origin; `Resume` and `Wake` dispatch on that origin, defaulting to `Active` except that dormant `Wake` with origin `Proposed` returns to `Proposed`. Dormant `Checkin` and `Reparent` preserve the origin.

`cosmo_host/native/cosmo_kernel/src/json.rs` rejects invalid UTF-8, nesting deeper than 64 outside strings, and unpaired `\u` surrogates before delegating to `serde_json`; helpers preserve raw values, member order, and duplicate keys where their signatures say so, and reject escaped keys, non-plain strings, signed or fractional unsigned numbers, and oversized lists according to each helper.

`cosmo_host/native/cosmo_kernel/src/kernel_port.rs` maps parse and validation failures to fixed `{"error":"..."}` replies, rejects escaped or duplicate known keys, ignores unknown keys, and accepts only non-negative integer syntax within `u32` range for numeric fields, converting through `usize` with saturation to `usize::MAX`.

`cosmo_host/native/cosmo_kernel/src/protocol.rs` requires an envelope object with version, sequence, type, run id, and object body; a different present version yields `Fatal` with `unsupported_version`, other shape failures yield `invalid_envelope`. Unknown types and invalid events are non-fatal error frames. After an `open` event binds a run, frames for another run yield `wrong_run`. If any generated frame exceeds `MAX_FRAME`, the session restores the prior sequence counter and returns `TooLarge`.

## Connections

The binaries depend only on `std::io`, `std::process::ExitCode`, `frame`, and their handler module. `kernel_port` depends on `cycle`, `phase`, `json`, and `serde_json::value::RawValue`. `protocol` depends on `frame::MAX_FRAME`, `json`, and types and edit checks from `turn`. `frame` depends only on `std::io`. `cycle` and `phase` have no imports in the shown code.

## Review notes

Check that wire names in `name`/`from_name`, event dispatch, and reply formatting change together, and that new events are handled in both `kernel_port` and any binary path that reaches them. Check limit changes jointly across `frame::MAX_FRAME`, `verify::MAX_FRAME` uses, protocol delta/run-id/list limits, and generated-frame rollback. Check origin handling for every new held, dormant, or self-step transition, especially cases that must preserve rather than clear `Origin`. Check duplicate, escaped, unknown, and missing keys separately in `json`, `kernel_port::request`, and `protocol::envelope`/`Object::read`, since they treat those cases differently.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs`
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
