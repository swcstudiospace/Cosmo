<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel/src","sourcesHash":"24c8c10c22b486f7f1492ab5f0d785cd84b35d091810e9df28fb5ada79fc99e2","sourceSha":"8de6d40ff921abd332e32934750f6977df7564c8","sources":["cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs","cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs","cosmo_host/native/cosmo_kernel/src/cycle.rs","cosmo_host/native/cosmo_kernel/src/frame.rs","cosmo_host/native/cosmo_kernel/src/json.rs","cosmo_host/native/cosmo_kernel/src/kernel_port.rs","cosmo_host/native/cosmo_kernel/src/lib.rs","cosmo_host/native/cosmo_kernel/src/phase.rs","cosmo_host/native/cosmo_kernel/src/protocol.rs"]} -->
# cosmo_host/native/cosmo_kernel/src

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust `cosmo_kernel` crate, providing state machines and strict JSON and framing helpers exposed through four stdin/stdout port binaries.

## Interface

- `cosmo_host/native/cosmo_kernel/src/lib.rs` declares public modules `cycle`, `frame`, `kernel_port`, `phase`, `protocol`, `turn`, and `verify`, a crate-private `json` module, and `VERSION`; it forbids unsafe code.
- `cosmo_host/native/cosmo_kernel/src/frame.rs` exports `MAX_FRAME`, `Incoming::{Payload, Done, Truncated, TooLarge}`, `read_frame`, `read_frame_within`, and `write_frame`.
- `cosmo_host/native/cosmo_kernel/src/cycle.rs` exports `MIN_BRANCHES`, `MAX_BRANCHES`, `MAX_RETRIES`, `Stage`, `Event`, `Cycle::{new, stage, chosen, retries, deadlocked, step}`.
- `cosmo_host/native/cosmo kernel/src/phase.rs` is not used; the actual path is `cosmo_host/native/cosmo_kernel/src/phase.rs`, exporting `State`, `Event`, `Origin`, `Step`, their `name`/`from_name` conversions where present, and `step(state, event, origin, evidence)`.
- `cosmo_host/native/cosmo_kernel/src/kernel_port.rs` exports `FRAME_TOO_LARGE` and stateful `Machines::handle(&​mut self, payload) -> Vec<​u8>`.
- `cosmo_host/native/cosmo_kernel/src/protocol.rs` re-exports `MAX_FRAME` and exports `VERSION`, size/count limits, `Reason`, `Answer::{Echo, Reply, Fatal, TooLarge}`, and `Session::{new, handle, error}`.
- `cosmo_host/native/cosmo_kernel/src/bin/cosmo_kernel_port.rs` drives `Machines`; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_turn_port.rs` drives `Session`; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs` calls `verify::handle`; `cosmo_host/native/cosmo_kernel/src/bin/cosmo_distro_port.rs` calls `verify::distro_handle`. Only those call signatures are visible here for `verify` and `turn` internals.

## Contracts

- Framing in `frame.rs` is a 4-byte big-endian length followed by the payload; `MAX_FRAME` is 1,048,576. Oversized announced lengths return `TooLarge` without reading the payload; EOF before a frame is `Done`, EOF or read error inside a frame is `Truncated`.
- All four binaries exit 0 on `Done`, 2 on `Truncated`, 3 on `TooLarge`, and 5 when writing a normal reply fails. On `TooLarge`, the kernel, verify, and distro ports write `FRAME_TOO_LARGE` and the turn port writes `Session::error("", Reason::FrameTooLarge)`, ignoring write failure there. The turn port additionally exits 4 after writing an `Answer::Fatal` frame.
- `cycle.rs` refuses events by returning `false`: `Open` accepts only 3–9 branches, and re-opening from `Reflect` requires `deadlocked()` and fewer than `MAX_RETRIES` retries. `Score` requires `Reflect`, an `Unscored` branch, and marks ≤1000; truth below 920 or `power_veto` vetoes, otherwise the score is `(truth*50 + beauty*25 + power*25)/100`. Collapse requires an `Alive` branch; surge requires exactly one `Alive` score above 920. `Emit` requires `Collapsed`, `Archive` requires `Emitted`.
- `phase.rs::step` returns `accepted: false` with the input state and origin unchanged for unlisted transitions. `Land` requires `Active` plus `evidence`. `Held` resumes according to `Origin`, with `Active` or `None` returning to `Active`; `Landed` has no outgoing transition in the shown table.
- `json.rs` rejects non-UTF-8 input, nesting deeper than 64 outside strings, and unpaired `\u` surrogates through `within_limits` before `serde_json` parsing. `all_members` preserves order and duplicates and yields `None` for keys that required unescaping; `text` rejects strings containing backslashes; `unsigned` accepts only ASCII digits.
- `kernel_port.rs` rejects invalid JSON, non-objects, escaped keys, and duplicate known keys; unknown keys are skipped. Numbers must be non-negative decimal `u32` values without signs, points, or exponents. Errors become `{"error":"<​fixed string>"}` replies.
- `protocol.rs` requires an envelope object with `v`, `seq`, `type`, `run_id`, and an object `body`; a version other than 1 yields `Fatal`, other envelope defects yield an `invalid_envelope` reply. The first `Open` event binds the session run; later frames for another run, and `echo` frames for another bound run, get `wrong_run`. If a generated frame exceeds `MAX_FRAME`, `Session` restores its sequence counter to the value before that event and returns `TooLarge`.

## Connections

- The binaries depend only on `std::io`, `std::process::ExitCode`, `frame`, and their respective handlers.
- `kernel_port.rs` depends on `cycle`, `phase`, and `json`; `protocol.rs` depends on `frame`, `json`, and `turn` types including `turn::edit`; `json.rs` depends on `serde`, `serde_json`, and `std::collections::HashSet`.

## Review notes

- Check any change to wire names, exit codes, `FRAME_TOO_LARGE`, or error strings against all four binaries, since they duplicate the loop and exit constants.
- Re-check limit changes for consistency among `frame::MAX_FRAME`, `verify::MAX_FRAME` as used by the verify/distro ports, and `protocol` limits such as `MAX_DELTA` and `MAX_RUN_ID`.
- For `phase.rs` and `cycle.rs`, test refused transitions as well as accepted ones, including retry exhaustion, surge ties, and resume from each `Origin`.
- For `json.rs` and `protocol.rs`, test duplicate keys, escaped keys, unknown fields, surrogate pairs, depth at exactly 64, and sequence rollback when an effect frame is too large.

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
