<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"2642afa90dbe2e518cec95d085331fe712f9f466df77a297229ca7d86171f45b","sourceSha":"fb7658f0d55e25779bd9aa60ea7d360c21966d9f","sources":["cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/journal.rs","cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides the Rust NIF boundary for `Elixir.CosmoHost.Native`, confined workspace file access and session-journal framing in the same crate, plus a minimal Solana/SOON anchor program.

## Interface

In `cosmo_host/native/cosmo_native/src/lib.rs`, `rustler::init!("Elixir.CosmoHost.Native")` registers the NIFs; no Elixir callers are shown in the given source. `turn_new/0` returns a `ResourceArc<​TurnState>` wrapping `Mutex<​Session>`; `turn_frame/2` returns `{:reply, frames}`, `{:echo, [payload]}`, or `{:fatal, [frame]}`. `edit_check/3` returns `accepted` or `{why, edit, line}`. `kernel_version/0` returns `cosmo_kernel::VERSION`. `phase_step/4` returns `{accepted, state, origin}` or an `unknown_state`/`unknown_event`/`unknown_origin` atom. `cycle_new/0` and `cycle_step/2` return and advance `ResourceArc<​CycleState>`, with `cycle_step/2` yielding `{accepted, cycle, stage, chosen, deadlocked}`.

In `cosmo_host/native/cosmo_native/src/fs.rs`, the NIFs are `fs_read/4` → `{:ok, {data, mode}}` as `(Binary, u32)`, `fs_list/3` → `[{name, kind, size}]` with `directory`/`symlink`/`regular`/`other` atoms, and `fs_create/4`/`fs_replace/5` → `done`, all returning `Fault` on failure (`Symlink`, `NotDirectory`, `NotRegular`, `Exists`, `Changed`, `TooLarge(u64)`, `Io(String)`). In `cosmo_host/native/cosmo_native/src/journal.rs`, the public Rust items are `MAX_FRAME`, `header/1`, `scan/1` returning `Scan { frames, valid, status }`, and `followed/2`; the NIF wrappers are `journal_header/1` (error atom `too_large`), `journal_scan/1` returning `{payloads, valid_length, :ok | {:corrupt, offset}}`, and `journal_followed/2`. In `cosmo_host/native/witness_program/src/lib.rs`, `entrypoint!(process_instruction)` exposes `process_instruction/3`.

## Contracts

In `fs.rs`, `name/1` rejects empty, `.`, `..`, any name containing `/`, and any name containing NUL, all as `Fault::Io("not a file name")`. `walk/3` opens the root with `O_RDONLY | O_DIRECTORY` from `AT_FDCWD`, then for each part optionally `mkdirat` with mode `0o755` (ignoring `AlreadyExists`) and opens it via `open_dir/2` with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW`; `ENOTDIR`/`ELOOP` with a symlink maps to `Fault::Symlink`, other `ENOTDIR` to `Fault::NotDirectory`. `read_at/3` opens with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK` (mapping `ELOOP` to `Symlink`), rejects non-regular files with `NotRegular`, rejects `meta.len() > max` with `TooLarge`, reads at most `max + 1` bytes, and re-checks the length; returned mode is masked with `0o7777`. `fs_create/4` writes a uniquely named `.cosmo-tmp-<​pid>-<​counter>-<​nanos>` file with `O_CREAT | O_EXCL` and `linkat`s it to the destination, mapping `AlreadyExists` to `Fault::Exists`; `Temp`'s `Drop` `unlinkat`s the temporary name. `fs_replace/5` first verifies the current content equals `expected` exactly (a too-large or differing read becomes `Fault::Changed`), then uses `renameat2` with `RENAME_EXCHANGE`; on `EINVAL`/`ENOSYS` it warns once via `Once` and falls back to `renameat`, and after a successful exchange it re-verifies the displaced file under the temporary name, exchanging back and returning the fault if that check fails. `fs_list/3` skips `.`/`..` and entries whose `fstatat` fails, and iterates with `while entries.len() <​= MAX_LISTED` (100_000).

In `journal.rs`, a frame is `<​<​size::32, size_crc::32, crc::32, payload>>` big-endian with a 12-byte header; `MAX_FRAME` is 16 MiB, and `header/1` returns `None` above it. `next/1` treats a short tail, a truncated payload, or a checksum mismatch followed only by zero bytes as torn (`Status::Ok`, `valid` stopping at the last whole frame), and treats an over-cap size or a checksum mismatch with non-zero trailing bytes as `Status::Corrupt(at)`. `followed/2` reports whether any intact frame starts at any offset strictly after `at`. `journal_scan/1` builds payloads with `make_subbinary` and drops any that fail via `filter_map`.

In `lib.rs`, `turn_frame/2` locks the session with `unwrap_or_else(PoisonError::into_inner)` and maps both `Answer::Fatal` and `Answer::TooLarge` to the `fatal` atom. `cycle_step/2` decodes the event term, returning `Error::BadArg` on decode failure, clones the stored `Cycle`, and returns the original `ResourceArc` when the step is not accepted. `process_instruction/3` in `witness_program/src/lib.rs` ignores program id and accounts, emits `msg!("cosmo-witness-anchor")` and `sol_log_data(&[instruction_data])`, and always returns `Ok(())`.

## Connections

`cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel::cycle::{Cycle, Event}`, `cosmo_kernel::phase`, `cosmo_kernel::protocol::{Answer, Session}`, and `cosmo_kernel::turn::edit::{Span, Verdict, Why}`, plus `rustler`. `fs.rs` depends on `libc` syscalls (`openat`, `fstatat`, `mkdirat`, `linkat`, `renameat2`, `fdopendir`, `readdir`), `std::os::fd` types, and `rustler`. `journal.rs` depends on `crc32fast` and `rustler`. `witness_program/src/lib.rs` depends on `solana_program` (`entrypoint!`, `msg`, `sol_log_data`). `fs` and `journal` NIFs use `DirtyIo` and `DirtyCpu` schedulers respectively, and `turn_frame/2` and `edit_check/3` use `DirtyCpu`, while the remaining `lib.rs` NIFs declare no scheduler.

## Review notes

Check any change to `name/1`, `open_dir/2`, or `walk/3` against every `Fault` variant each caller can return, and confirm the root open in `walk/3` still lacks `O_NOFOLLOW` unless intentionally changed. Verify `MAX_LISTED` loop bounds, the `max + 1` read in `read_at/3`, and mode masking when touching `fs.rs`. For `fs_replace/5`, re-test the exchange-back path, the `EINVAL`/`ENOSYS` fallback, and the pre-swap `expected` check. For `journal.rs`, preserve the torn-versus-corrupt distinction, the over-cap-is-corrupt rule, and that `journal_scan/1` silently drops failed subbinaries. For `lib.rs`, confirm scheduler attributes, `BadArg` on malformed `cycle_step/2` events, and that a rejected cycle step returns the unchanged resource.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/journal.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
