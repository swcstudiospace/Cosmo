<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"5f9193ae2544c4103b6f2c8d4c29e1b843a74f392dc8bbc6d01d704259ea553e","sourceSha":"1c9210de2d1d5083f50c773ba19f715da805a1b0","sources":["cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust native boundary for CosmoHost, exposing kernel operations and confined workspace file access to Elixir, plus a minimal Solana witness program.

## Interface

`cosmo_host/native/cosmo_native/src/lib.rs` registers NIFs for `Elixir.CosmoHost.Native` via `rustler::init!`. Exported names:

- `turn_new/0` returns a `TurnState` resource wrapping `Mutex<​Session>`; `turn_frame/2` (`DirtyCpu`) takes that resource and a binary payload and returns `{reply, frames}`, `{echo, [payload]}`, or `{fatal, [frame]}`.
- `edit_check/3` (`DirtyCpu`) takes `total`, `shown` spans, and `edit` spans and returns `accepted` or `{why, edit_index, line}` with `why` in `no_edits`, `too_many`, `out_of_range`, `unseen_lines`, `overlap`.
- `kernel_version/0` returns `cosmo_kernel::VERSION`; `phase_step/4` takes state/event/origin strings and an `evidence` bool and returns `{accepted, state_name, origin_name}` or `unknown_state`/`unknown_event`/`unknown_origin`.
- `cycle_new/0` returns a `CycleState` resource; `cycle_step/2` decodes a `CycleEvent` (`Open`, `Score`, `CollapseChoice`, `CollapseSurge`, `Emit`, `Archive`) and returns `{accepted, cycle, stage, chosen, deadlocked}`.

`cosmo_host/native/cosmo_native/src/fs.rs` adds `DirtyIo` NIFs `fs_read/4` (`{data, mode}`), `fs_list/2` (`[{name, directory|symlink|regular|other, size}]`), `fs_create/4` and `fs_replace/5` (`done`), all returning `Fault` variants `Symlink`, `NotDirectory`, `NotRegular`, `Exists`, `Changed`, `TooLarge(n)`, `Io(String)` on error. `cosmo_host/native/witness_program/src/lib.rs` exports a Solana `entrypoint!` `process_instruction/3`.

## Contracts

In `cosmo_host/native/cosmo_native/src/fs.rs`, `name/1` rejects empty, `.`, `..`, `/`-containing, and NUL-containing path components with `Io("not a file name")`. `walk/3` opens the root with `O_RDONLY|O_DIRECTORY` without `O_NOFOLLOW`, then opens each component with `O_RDONLY|O_DIRECTORY|O_NOFOLLOW` via `open_dir/2`, mapping `ENOTDIR`/`ELOOP` on a symlink to `Symlink` and other `ENOTDIR` to `NotDirectory`; with `create` it `mkdirat`s each component (`0o777`), ignoring `AlreadyExists`. `read_at/3` opens with `O_RDONLY|O_NOFOLLOW|O_NONBLOCK`, maps `ELOOP` to `Symlink`, requires a regular file (`NotRegular`), rejects `len > max` as `TooLarge`, and re-checks after reading `max + 1` bytes. `fs_list/3` caps output at `MAX_LISTED` (100,000), skips `.`/`..`, uses `AT_SYMLINK_NOFOLLOW` stat, and silently skips entries whose stat fails. `Temp::write` creates `.cosmo-tmp-{pid}-{counter}-{nanos}` with `O_CREAT|O_EXCL|O_NOFOLLOW`, writes content, sets mode, and `Drop` unlinks the temp name. `fs_create/4` hard-links the temp to the destination, mapping `AlreadyExists` to `Exists`. `fs_replace/5` verifies current content equals `expected` via `read_at/3` (mismatch or `TooLarge` becomes `Changed`) before `renameat2` with `RENAME_EXCHANGE`, falls back to plain `renameat` on `EINVAL`/`ENOSYS` without the second check, and otherwise re-verifies the displaced temp content and exchanges back on failure. Empty `parts` yields `NotRegular` from `parent/3`.

In `cosmo_host/native/cosmo_native/src/lib.rs`, `turn_frame/2` recovers a poisoned mutex via `PoisonError::into_inner`. `cycle_step/2` maps decode failure to `Error::BadArg`, steps a clone, and returns the original resource arc when not accepted. The witness `process_instruction` ignores program id and accounts, logs `cosmo-witness-anchor` and `sol_log_data(&[instruction_data])`, and always returns `Ok(())`.

## Connections

`cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel` (`cycle::{Cycle, Event}`, `phase`, `protocol::{Answer, Session}`, `turn::edit`), `rustler`, and `std::sync::Mutex`. `cosmo_host/native/cosmo_native/src/fs.rs` depends on `libc` syscalls (`openat`, `fstatat`, `mkdirat`, `linkat`, `renameat`/`renameat2`, `fdopendir`/`readdir`, `unlinkat`), `rustler`, and the crate-internal `binary/2` helper. `cosmo_host/native/witness_program/src/lib.rs` depends only on `solana_program`.

## Review notes

Check that any new path component still flows through `name/1` and `open_dir/2` rather than a direct filesystem call, that `O_NOFOLLOW` and the `ELOOP`/`ENOTDIR` mappings in `open_dir/2` and `read_at/3` are preserved, and that `fs_replace/5`'s pre- and post-exchange `unchanged` checks and exchange-back are not dropped (including the `EINVAL`/`ENOSYS` fallback path, which skips the second check). Verify new NIFs pick the correct scheduler (`DirtyIo` for blocking disk calls in `cosmo_host/native/cosmo_native/src/fs.rs`, `DirtyCpu` for `turn_frame`/`edit_check`) and that `Fault` and atom additions stay consistent with what Elixir callers match on. For `cycle_step/2`, confirm rejected steps still return the original resource. For the witness program, confirm it still stores no state and returns `Ok` for arbitrary instruction data.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
