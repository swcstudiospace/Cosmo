<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"aa0dded85a5cfa53da9020eabbb289a68ec2be4381e0153e94afda3dc8965053","sourceSha":"d2ba766354b5487d53e69f5c18e834e3dca13840","sources":["cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/journal.rs","cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/native` provides the Rust NIF boundary for `Elixir.CosmoHost.Native` and a separate on-chain program that logs instruction data.

## Interface

`cosmo_host/native/cosmo_native/src/lib.rs` exports `turn_new/0`, `turn_frame/2` (`DirtyCpu`), `edit_check/3` (`DirtyCpu`), `kernel_version/0`, `phase_step/4`, `cycle_new/0`, `cycle_step/2`, plus resource types `TurnState` and `CycleState`; `rustler::init!` registers them under `Elixir.CosmoHost.Native`. Internal helpers `binary/2` in the same file are used by `turn_frame` and by `fs.rs`.

`cosmo_host/native/cosmo_native/src/fs.rs` exports `fs_read/3`, `fs_list/2`, `fs_create/4`, `fs_replace/5`, all `DirtyIo`, returning tagged results against `Fault` (`Symlink`, `NotDirectory`, `NotRegular`, `Exists`, `Changed`, `TooLarge(u64)`, `Io(String)`).

`cosmo_host/native/cosmo_native/src/journal.rs` exports `journal_header/1`, `journal_scan/1`, `journal_followed/2`, all `DirtyCpu`, wrapping public Rust functions `header/1`, `scan/1`, `followed/2`, types `Scan` and `Status`, and constant `MAX_FRAME` (16 MiB).

`cosmo_host/native/witness_program/src/lib.rs` exports a single Solana `entrypoint!` handler, `process_instruction/3`.

## Contracts

In `fs.rs`, `name/1` rejects empty names, `.`, `..`, any `/`, and embedded NUL. `walk/3` opens the root with `O_RDONLY|O_DIRECTORY` (no `O_NOFOLLOW`), then each segment via `open_dir` with `O_NOFOLLOW|O_DIRECTORY`, mapping `ENOTDIR`/`ELOOP` on a symlink to `Fault::Symlink` and plain `ENOTDIR` to `Fault::NotDirectory`. With `create`, each segment is `mkdirat`'d (`0o755`) before opening, ignoring only `AlreadyExists`. `read_at/3` opens with `O_RDONLY|O_NOFOLLOW|O_NONBLOCK`, maps `ELOOP` to `Symlink`, requires a regular file, and returns `TooLarge(len)` when metadata length or bytes read past `max` (it reads `max + 1` to detect growth). `parent/3` returns `NotRegular` for an empty path. `fs_create` writes a `Temp` file (`O_CREAT|O_EXCL|O_NOFOLLOW`, name from pid, atomic counter, and nanotime) then `linkat`s it into place, returning `Exists` on `AlreadyExists`; `Temp`'s `Drop` unlinks its name. `fs_replace` re-reads the target (`unchanged`, `Changed` on mismatch or overflow) before `renameat2` with `RENAME_EXCHANGE`, falls back to `renameat` on `EINVAL`/`ENOSYS` (warned once via `Once`), and after exchange re-checks the displaced temp and exchanges back if that check fails. `fs_list` caps traversal at `MAX_LISTED` (100,000) by looping while `entries.len() <​= MAX_LISTED`, skips `.`/`..` and entries whose `fstatat` (`AT_SYMLINK_NOFOLLOW`) fails, and classifies entries as `directory`, `symlink`, `regular`, or `other`.

In `journal.rs`, a frame is a 12-byte big-endian header (payload size, CRC-32 of the size bytes, CRC-32 of the payload). `header/1` returns `None` above `MAX_FRAME`, surfaced by `journal_header` as `{:error, :too_large}`. `scan/1` returns payload offsets, the valid byte count, and `Status::Ok` or `Corrupt(offset)`: a truncated tail or a checksum mismatch whose trailing bytes are all zero is treated as torn (`Ok`), while a non-zero trailing mismatch or a size above `MAX_FRAME` is `Corrupt`. `followed/2` reports whether any intact frame starts at any offset after `at`.

In `lib.rs`, `turn_frame` locks the `Session` (recovering a poisoned lock via `PoisonError::into_inner`) and maps `Answer` to `reply`/`echo`/`fatal`. `phase_step` maps unknown names to `unknown_state`/`unknown_event`/`unknown_origin`. `edit_check` maps `Verdict::Refused` reasons to `no_edits`, `too_many`, `out_of_range`, `unseen_lines`, or `overlap` with the edit index and line. `cycle_step` decodes the event term, returning `badarg` on decode failure, clones the cycle, and returns the original `ResourceArc` when the step is not accepted.

In `witness_program/src/lib.rs`, `process_instruction` ignores program id and accounts, calls `sol_log_data` with the instruction data, and always returns `Ok`.

## Connections

`lib.rs` depends on `cosmo_kernel` (`cycle::{Cycle, Event}`, `phase`, `protocol::{Answer, Session}`, `turn::edit::{Span, Verdict, Why}`), `rustler`, and `std::sync`. `fs.rs` depends on `libc` syscalls (`openat`, `fstatat`, `mkdirat`, `linkat`, `renameat2`, `renameat`, `fdopendir`/`readdir`/`closedir`, `unlinkat`), `rustler`, and `crate::binary`. `journal.rs` depends on `crc32fast` and `rustler`. The witness program depends only on `solana_program` and is not referenced by the NIF crate in the shown sources.

## Review notes

Check that changes to `fs.rs` keep `O_NOFOLLOW` on every segment and on `read_at`/`Temp`, preserve the `ENOTDIR`/`ELOOP`-to-`Symlink` mapping, and keep the `max + 1` read and pre/post-swap `unchanged` checks in `fs_replace`, including the `ENOSYS`/`EINVAL` fallback path. Verify `Temp` naming stays unique under concurrency and that `Drop` still runs on error paths. For `journal.rs`, re-check the zero-trailing-bytes torn test, the `MAX_FRAME` checks in both `next/1` and `followed/2`, and the offset arithmetic (`at + HEADER`). For `lib.rs`, confirm scheduler attributes, the poisoned-lock recovery, and that rejected cycle steps return the original resource. For the witness program, confirm account/program-id arguments remain unused and the handler still succeeds for arbitrary data.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/journal.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
