<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel/src","sourcesHash":"7d94e9520ab36befe62a6e7948439c8509c889c06ecd359c4976fef8e6c27e3e","sourceSha":"6f1bd2707f04a6300d4ab670a986961aae9d59ff","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs"]} -->
# cosmo_host/native/cosmo_kernel/src

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust implementation of the Cosmo kernel, exposing pure phase, cycle, and turn-protocol state machines through framed stdin/stdout port processes.

## Interface

The crate root is `cosmo_host/native/cosmo_kernel/src/lib.rs`, which forbids unsafe code, exports `VERSION`, and declares public modules `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, `turn`, and `verify`, plus private `json`; only the listed files are described here.

In `cosmo_host/native/cosmo_kernel/src/frame.rs`, `MAX_FRAME` is 1,048,576 bytes, `Incoming` distinguishes `Payload`, `Done`, `Truncated`, and `TooLarge`, and `read_frame`, `read_frame_within`, and `write_frame` are called by all four port binaries.

In `cosmo_host/native/cosmo_kernel/src/phase.rs`, `State`, `Event`, `Origin`, `Step`, and the pure function `step` are used by `kernel_port`; in `cosmo_host/native/cosmo_kernel/src/cycle.rs`, `Cycle::new`, `stage`, `chosen`, `retries`, `deadlocked`, and `step`, together with `MIN_BRANCHES`, `MAX_BRANCHES`, and `MAX_RETRIES`, are used by `kernel_port`.

In `cosmo_host/native/cosmo_kernel/src/kernel_port.rs`, `Machines::default` and `Machines::handle` serve `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs`, and `FRAME_TOO_LARGE` is also written by the verify and distro ports on oversized input.

In `cosmo_host/native/cosmo_kernel/src/protocol.rs`, `Session::new`, `Session::handle`, `Session::error`, `Answer`, and `Reason` serve `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs`; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs` calls `verify::handle`, and `cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs` calls `verify::distro_handle`, both with `verify::MAX_FRAME` as the read limit.

Functions in `cosmo_host/native/cosmo_kernel/src/json.rs` are `pub(crate)`: `parse`, `all_members`, `members`, `items`, `first`, `string`, `text`, `flag`, and `unsigned` are called from `kernel_port` and `protocol`.

## Contracts

Framing in `frame.rs` is a 4-byte big-endian length followed by that many bytes; `read_frame_within` returns `Done` only on clean end-of-input before a prefix, `Truncated` on partial prefix, partial payload, or read error, and `TooLarge` when the announced length exceeds the supplied limit, without reading the payload.

All four binaries loop until `Done`, exiting 0 then, 2 on `Truncated`, 3 on `TooLarge` after attempting one error frame, and 5 when writing a reply fails; `cosmo_turn_port.rs` additionally exits 4 on `Answer::Fatal`, while `Answer::TooLarge` maps to 3.

In `phase.rs`, `step` returns `accepted: false` with unchanged state and origin for any unlisted transition; `Landed` is reached only from `Active` with `evidence` true, `Held` records `Origin::Active` or `Origin::Gated`, and `Resume` from `Held` returns to `Gated` only when the stored origin is `Gated`.

In `cycle.rs`, `Open` requires 3 to 9 branches and, from `Reflect`, requires a deadlocked cycle and fewer than 3 retries; `Score` requires `Reflect`, an unscored branch, and marks at most 1000, vetoing when truth is below 920 or `power_veto` is set, otherwise storing `(truth*50 + beauty*25 + power*25) / 100`; `CollapseSurge` succeeds only when exactly one live branch scores above 920, and refused events return `false`.

In `kernel_port.rs`, duplicate known keys and escaped keys produce fixed error replies, unknown top-level keys are skipped, and `RESET` restores default phase state or a fresh cycle and replies with `accepted: true`.

In `protocol.rs`, the envelope must contain exactly the five fields `v`, `seq`, `type`, `run_id`, and `body`, with version judged before shape when present; `run_id` is capped at 128 bytes, payloads over `MAX_FRAME` yield `Answer::TooLarge`, a version mismatch yields `Answer::Fatal`, and once an `open` event binds a run, frames for another run are answered `wrong_run`; if a generated frame exceeds `MAX_FRAME`, `Session` restores its sequence counter to the value before that event and drops the event's frames.

In `json.rs`, `parse` rejects non-UTF-8 input, nesting deeper than 64, and unpaired `\u` surrogates before delegating to `serde_json`; `text` rejects strings containing a backslash, and `unsigned` accepts only ASCII digits.

## Connections

The binaries depend only on `std::io`, `std::process::ExitCode`, and the library crate; `frame.rs` and `cycle.rs` and `phase.rs` use only `std`, while `json.rs` depends on `serde`, `serde_json`, and `std::collections::HashSet`, and `kernel_port.rs` and `protocol.rs` depend on `serde_json::value::RawValue` and the internal `json`, `phase`, `cycle`, and `turn` modules.

## Review notes

When changing exit behaviour, check that all four binaries in `cosmo_host/native/cosmo_kernel/src/bin/` keep exit codes 2, 3, and 5 aligned and that the turn port keeps 4 reserved for protocol-fatal answers.

When changing limits, check `frame::MAX_FRAME`, `verify::MAX_FRAME`, and the protocol constants in `protocol.rs` together, since ports read with one limit and `Session::handle` enforces another.

When changing wire names, check `State::name` and `from_name`, `Event::from_name`, `Origin::name`, `Stage::name`, and the string literals in `kernel_port.rs` and `protocol.rs` together, because replies are built by string formatting rather than serialization.

When changing `json.rs`, check callers that rely on backslash-free keys and values, duplicate-key rejection, and raw-text preservation, since several protocol writers insert previously validated strings into output without escaping.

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
