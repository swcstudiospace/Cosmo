<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_native","sourcesHash":"227f7f71c3e4a79fd36144bfd7a12d04c0b2335eb4468efc69f024f333741f80","sourceSha":"1c31760dc66678018042fa7639601c9a829e9b8c","sources":["cosmo_host/native/cosmo_native/src/compute.rs","cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/journal.rs","cosmo_host/native/cosmo_native/src/lib.rs"]} -->
# cosmo_host/native/cosmo_native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust NIF layer exposing bounded compute, confined workspace file access, session-journal framing, and kernel-twin state machines to `Elixir.CosmoHost.Native`.

## Interface

All NIFs are registered by `rustler::init!("Elixir.CosmoHost.Native")` in `cosmo_host/native/cosmo_native/src/lib.rs`; no Elixir call sites are shown in the given sources.

- `cosmo_host/native/cosmo_native/src/lib.rs`: `turn_new/0` and `turn_frame/2` over a `Mutex<​Session>` resource, `edit_check/3`, `kernel_version/0`, `phase_step/4`, and `cycle_new/0`/`cycle_step/2` over an immutable `Cycle` resource. `turn_frame`, `edit_check` run on `DirtyCpu`; the rest on regular schedulers.
- `cosmo_host/native/cosmo_native/src/compute.rs` (`DirtyCpu` unless noted): `ast_search/3`, `ast_rewrite/4`, `anchor_build/5`, `anchor_verify/6`, `mob_lint_diff/2`, `mob_entitlements_scan/1`, `mob_risk_scan/1`; on `DirtyIo`: `ckpt_expand/2`, `ckpt_capture/4`, `ckpt_list/1`, `ckpt_status/3`, `ckpt_restore/3`, `mob_artifact_delta/3`.
- `cosmo_host/native/cosmo_native/src/fs.rs` (all `DirtyIo`): `fs_read/4` returning `{binary, mode}`, `fs_list/3` returning `{name, :directory|:symlink|:regular|:other, size}`, `fs_create/4`, `fs_replace/5`, both returning `:done` or a `Fault` tagged enum (`Symlink`, `NotDirectory`, `NotRegular`, `Exists`, `Changed`, `TooLarge(n)`, `Io(string)`).
- `cosmo_host/native/cosmo_native/src/journal.rs` (all `DirtyCpu`): `journal_header/1`, `journal_scan/1` returning `{payload_subbinaries, valid_length, :ok|{:corrupt, offset}}`, `journal_followed/2`; also crate-internal `header`, `scan`, `followed`, `Scan`, `Status`, `MAX_FRAME`.

## Contracts

- Bounds enforced in code: source 4 MiB, pattern/replacement 64 KiB, 10,000 matches, 2,000,000 match-work units, depth 512, 32 MiB match text in `compute.rs`; diff inputs 16 MiB; checkpoint sets 10,000 files, 64 MiB per file, 512 MiB total; directory listings stop after `MAX_LISTED` (100,000) plus one in `fs.rs`; journal payloads 16 MiB (`MAX_FRAME`). Exceeding most `compute.rs` bounds returns `Err(String)`; `mob_*` text functions return `BadArg`; `fs.rs` returns `Fault`.
- `ast_search`/`ast_rewrite` accept only `python`, `elixir`, `javascript`, `rust`; pattern and source must parse without errors; the pattern must reduce to a single expression/statement. `$NAME` binds one node, `$$$NAME` a run of named siblings, `$_`/`$$$ _` never bind, and a repeated metavariable must match identical text. Rewrite replaces only topmost matches and errors if a template metavariable is uncaptured or single/many-mismatched.
- `anchor_build`/`anchor_verify` require a 64-char lowercase-hex `content_hash` and non-blank `timestamp`, `correlation_id`, `task_id`, `programme_id`; canonical JSON is hand-built with sorted keys, `payload_version:1`, and `json_escape` emitting `\uXXXX` (with surrogate pairs) for control, DEL, and non-ASCII characters. Verify compares derived and expected hashes by length plus XOR-fold.
- Checkpoint paths in `compute.rs` must be relative, with no empty, `.`, or `..` components; `.cosmo-checkpoints` cannot be tracked; symlinks, non-regular files, and non-UTF-8 names under tracked directories are refused. `ckpt_capture` refuses an existing label and reuses a blob only if its size and SHA-256 match. `ckpt_restore` verifies every blob before writing, pre-flights all targets, then writes and removes files added since the manifest.
- `fs.rs` rejects names that are empty, `.`, `..`, contain `/`, or contain NUL; each path component is opened with `openat` using `O_NOFOLLOW|O_DIRECTORY`, and files with `O_NOFOLLOW`. `fs_read` requires a regular file and re-checks length after reading `max+1` bytes. `fs_create` links a temp file and fails with `Exists` rather than overwriting. `fs_replace` checks current content equals `expected` before and after `RENAME_EXCHANGE`, falling back to plain `renameat` on `EINVAL`/`ENOSYS`.
- `journal.rs` frames are `<​<​size:32, size_crc:32, payload_crc:32, payload>>` big-endian, CRC-32 via `crc32fast`. `scan` returns `Ok` for empty, torn, or zero-padded tails and `Corrupt(offset)` for bad checksums, payload mismatch with non-zero following bytes, or size over cap.

## Connections

`cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel::{cycle, phase, protocol, turn::edit}` and `rustler`. `compute.rs` depends on `tree_sitter` plus the Python, Elixir, JavaScript, and Rust grammars, and `sha2`. `fs.rs` depends on `libc` descriptor-relative syscalls and calls `crate::binary` from `lib.rs`. `journal.rs` depends on `crc32fast` and `rustler`.

## Review notes

- Check any change to caps, scheduler annotations, or error shapes (`String` vs `BadArg` vs `Fault` vs atom tuples), since callers must distinguish refusal from truncation (`ast_search` returns a `truncated` flag rather than erroring at match/text caps).
- In `compute.rs` checkpoint code, path-based symlink checks and later `fs::write`/`remove_file` are separate operations; compare against the descriptor-relative approach in `fs.rs` when touching either.
- Preserve manifest format (`R`/`F` lines, hex-encoded paths), blob reuse verification, and restore pass ordering; preserve canonical-JSON escaping exactly, as it changes the anchor hash.
- For `journal.rs`, test the torn-vs-corrupt boundary: truncated payloads, zero padding, flipped length/checksum bits, and frames after the damaged offset (`followed/2`).

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/compute.rs`
- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/journal.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
