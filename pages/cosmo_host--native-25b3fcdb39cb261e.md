<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"5d3fecab2de1f7f3c806cff9f4219338400c0b14cdae541457e4d868625adedd","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module contains the Rustler NIFs exposed to Elixir and a minimal Solana program for logging witness instruction data.

## Interface

- In `cosmo_host/native/cosmo_native/src/lib.rs`, `rustler::init!("Elixir.CosmoHost.Native")` registers `turn_new`, `turn_frame`, `edit_check`, `kernel_version`, `phase_step`, `cycle_new`, and `cycle_step`.
- `turn_new` returns a `ResourceArc<​TurnState>` wrapping `Mutex<​Session>`; `turn_frame` on `DirtyCpu` returns `{:reply, frames}`, `{:echo, [payload]}`, or `{:fatal, [frame]}` from `Answer`.
- `edit_check` on `DirtyCpu` takes `total`, `shown`, and `edits` line spans and returns `accepted` or `{:error, (why, edit, line)}` with `why` in `no_edits`, `too_many`, `out_of_range`, `unseen_lines`, `overlap`.
- `phase_step` returns `(accepted, state, origin)` or one of `unknown_state`, `unknown_event`, `unknown_origin`; `cycle_step` decodes a term into `CycleEvent`, returns `BadArg` on decode failure, and returns `(accepted, cycle, stage, chosen, deadlocked)`.
- In `cosmo_host/native/cosmo_native/src/fs.rs`, `DirtyIo` NIFs `fs_read`, `fs_list`, `fs_create`, and `fs_replace` are registered through the same crate; errors use the tagged `Fault` enum: `Symlink`, `NotDirectory`, `NotRegular`, `Exists`, `Changed`, `TooLarge(u64)`, `Io(String)`.
- In `cosmo_host/native/witness_program/src/lib.rs`, `entrypoint!(process_instruction)` exports `process_instruction`, which ignores program id and accounts, calls `msg!`, calls `sol_log_data(&[instruction_data])`, and returns `Ok(())`.

## Contracts

- In `cosmo_host/native/cosmo_native/src/fs.rs`, each path component is rejected when empty, `.`, `..`, contains `/`, or contains NUL; components after the root are opened with `openat` plus `O_NOFOLLOW`, with `O_DIRECTORY` for directories.
- The root is opened as a single `CString` from `AT_FDCWD` with `O_RDONLY | O_DIRECTORY` and without `O_NOFOLLOW`; `walk` optionally creates missing directories with `mkdirat(..., 0o755)`, ignoring only `AlreadyExists`.
- `read_at` opens with `O_NOFOLLOW | O_NONBLOCK`, requires a regular file, rejects `len > max` before reading and rejects data larger than `max` after reading `max + 1` bytes.
- `fs_list` emits at most one entry per `readdir` iteration while `entries.len() <​= MAX_LISTED`, skips `.` and `..`, and skips entries whose `fstatat(..., AT_SYMLINK_NOFOLLOW)` fails.
- `Temp::write` uses `O_CREAT | O_EXCL | O_NOFOLLOW`, writes all bytes, applies the requested mode, and `Drop` unlinks the temporary name without checking the result.
- `fs_create` uses `linkat`, maps `AlreadyExists` to `Exists`, and never calls `renameat` on that path; `fs_replace` checks content before exchange, uses `renameat2(..., RENAME_EXCHANGE)` when available, checks the displaced file after exchange, and exchanges back before returning failure.

## Connections

- `cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel::cycle::{Cycle, Event}`, `cosmo_kernel::phase`, `cosmo_kernel::protocol::{Answer, Session}`, `cosmo_kernel::turn::edit::{Span, Verdict, Why}`, and Rustler resource, binary, atom, and error types.
- `cosmo_host/native/cosmo_native/src/fs.rs` depends on `libc` calls including `openat`, `fstatat`, `mkdirat`, `linkat`, `renameat`, `renameat2`, `unlinkat`, `fdopendir`, `readdir`, and `closedir`, plus `crate::binary`.
- `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program::{account_info::AccountInfo, entrypoint, entrypoint::ProgramResult, msg, pubkey::Pubkey}` and `solana_program::log::sol_log_data`.

## Review notes

- Check scheduler attributes when NIFs change: `fs_*` are `DirtyIo`, `turn_frame` and `edit_check` are `DirtyCpu`, and the remaining NIFs in the shown code have no scheduler attribute.
- Check any change to root handling separately from component handling, because the root bypasses `name()` validation and `O_NOFOLLOW` while later components do not.
- Check `fs_replace` fallback behavior: on `EINVAL` or `ENOSYS` it prints once via `Once`, falls back to `renameat`, and returns `done` without the post-exchange displaced-file check performed on the exchange path.
- Check descriptor ownership in `fs_list`: `into_raw_fd` transfers the fd, the null-stream branch closes it explicitly, and other paths call `closedir`.
- Check error mapping edge cases: `open_dir` distinguishes `Symlink` from `NotDirectory` by calling `is_symlink` after the initial error, and `read_at` maps only `ELOOP` to `Symlink`.
- Check `cycle_step` resource identity: an accepted step returns a new `ResourceArc<​CycleState>`, while a rejected step returns the original arc; `turn_frame` recovers a poisoned mutex with `PoisonError::into_inner`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
