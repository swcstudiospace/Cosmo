<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"ed131f1483286d28dda81064009e75f729905214f8e884782faaed9aac24f708","sourceSha":"dc630993113e436eca9d3e56268f99d88e851585","sources":["cosmo_host/native/cosmo_native/src/fs.rs","cosmo_host/native/cosmo_native/src/journal.rs","cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides Rust NIFs for kernel interaction, confined workspace file access, session-journal framing, and secret redaction, plus a minimal Solana witness program.

## Interface

`cosmo_host/native/cosmo_native/src/lib.rs` registers `Elixir.CosmoHost.Native` and exports `turn_new/0`, `turn_frame/2` on a dirty CPU scheduler, `edit_check/3` on a dirty CPU scheduler, `kernel_version/0`, `phase_step/4`, `cycle_new/0`, and `cycle_step/2`; it also defines the `TurnState` and `CycleState` resources and the shared `binary/2` helper used by `cosmo_host/native/cosmo_native/src/fs.rs`. `cosmo_host/native/cosmo_native/src/fs.rs` exports `fs_read/3`, `fs_list/2`, `fs_create/4`, and `fs_replace/5`, all on dirty IO schedulers. `cosmo_host/native/cosmo_native/src/journal.rs` exports the NIFs `journal_header/1`, `journal_scan/1`, and `journal_followed/2` on dirty CPU schedulers, and the public Rust items `MAX_FRAME`, `header/1`, `scan/1`, `followed/2`, `Scan`, and `Status`. `cosmo_host/native/cosmo_redact/src/lib.rs` registers `Elixir.CosmoHost.Agent.Redact` and exports `scrub/1` on a dirty CPU scheduler. `cosmo_host/native/witness_program/src/lib.rs` exposes the Solana entrypoint `process_instruction/3`. No Elixir or other external call sites are shown in the given sources beyond these registration names.

## Contracts

In `cosmo_host/native/cosmo_native/src/fs.rs`, each path component is rejected as `Fault::Io("not a file name")` if it is empty, `.`, `..`, contains `/`, or contains NUL. `walk/3` opens the root with `O_RDONLY|O_DIRECTORY` without `O_NOFOLLOW`, then opens each component with `O_DIRECTORY|O_NOFOLLOW`; intermediate symlink and non-directory cases map to `Fault::Symlink` and `Fault::NotDirectory`. `read_at/3` opens with `O_NOFOLLOW|O_NONBLOCK`, maps `ELOOP` to `Fault::Symlink`, requires a regular file, and returns `Fault::TooLarge` when metadata length or bytes actually read exceed `max`, reading `max + 1` bytes to detect growth. `fs_create/4` creates missing parents via `mkdirat` ignoring `AlreadyExists`, writes an exclusively created temporary file, and uses `linkat`, mapping `AlreadyExists` to `Fault::Exists`. `fs_replace/5` checks current contents against `expected` before swapping, maps mismatch or oversize to `Fault::Changed`, exchanges temp and target with `renameat2`/`RENAME_EXCHANGE` where available, falls back to `renameat` on `EINVAL` or `ENOSYS`, re-checks the displaced file after exchange, and exchanges back on failure. `fs_list/2` skips `.` and `..`, skips entries whose `fstatat` fails, classifies by `S_IFMT`, and stops after at most `MAX_LISTED + 1` collected iterations.

In `cosmo_host/native/cosmo_native/src/journal.rs`, a frame header is 12 bytes: big-endian payload size, CRC-32 of the size bytes, and CRC-32 of the payload. `header/1` returns `None` above `MAX_FRAME` (16 MiB); `journal_header/1` maps that to `:too_large`. `scan/1` returns payload offsets, total valid bytes, and `Status::Ok` or `Status::Corrupt(offset)`; short tails, oversize-but-incomplete payloads, and all-zero trailing bytes are treated as torn and end as `Ok`, while bad checksums, oversize sound lengths, and non-zero trailing damage are `Corrupt`. `followed/2` reports whether any intact frame starts at any offset after `at`.

In `cosmo_host/native/cosmo_redact/src/lib.rs`, `redact/1` returns `None` when nothing is masked and `scrub/1` then returns the input binary itself. Masking replaces secret-span bytes with `*` except `\n`, `\r`, and existing `*`. Passes run in order: private keys, prefixed tokens, then context-named values. Recognised token shapes shown include `github_pat_`, `gh[pousr]_`, `sk-`/`sk-ant-`, `AKIA`/`ASIA`, `AIza`, `xox[abprs]-`, and three-part `eyJ` JWTs, each with minimum body lengths and boundary checks. Named-value handling covers bearer headers, URL passwords, and assignment keys listed in `KEYS`, with exemptions for references and certain identifier-shaped values in code contexts.

In `cosmo_host/native/witness_program/src/lib.rs`, `process_instruction/3` ignores program id and accounts, emits a log message and `sol_log_data` of the instruction data, and returns `Ok(())`.

In `cosmo_host/native/cosmo_native/src/lib.rs`, `turn_frame/2` locks the session mutex, recovering from poisoning via `PoisonError::into_inner`, and maps kernel answers to `:reply`, `:echo`, or `:fatal`. `cycle_step/2` decodes the event term, returning `badarg` on decode failure, returns a new `CycleState` resource only when the step is accepted, and otherwise returns the original resource. `phase_step/4` returns `unknown_state`, `unknown_event`, or `unknown_origin` atoms for unrecognised names. `edit_check/3` maps kernel verdicts to `:accepted` or an error tuple of reason atom, edit index, and line.

## Connections

`cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel` (`cycle`, `phase`, `protocol`, `turn::edit`), `rustler`, and the standard library. `cosmo_host/native/cosmo_native/src/fs.rs` depends on `libc`, `rustler`, and Unix fd APIs. `cosmo_host/native/cosmo_native/src/journal.rs` depends on `crc32fast` and `rustler`. `cosmo_host/native/cosmo_redact/src/lib.rs` depends only on `rustler` and the standard library. `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program`.

## Review notes

Check changes to path-component validation, `openat` flags, and error-code mapping in `cosmo_host/native/cosmo_native/src/fs.rs`, since these determine confinement and `Fault` variants. Check fd ownership in `fs_list/2` around `fdopendir`/`closedir`, temporary-file naming and `Drop` unlinking, and the exchange/fallback and swap-back logic in `fs_replace/5`. Check torn-versus-corrupt boundaries in `cosmo_host/native/cosmo_native/src/journal.rs`, especially zero-filled tails, oversize lengths, and `followed/2` scanning. Check scheduler attributes on NIFs, mutex poisoning behaviour, and the accepted-only resource replacement in `cycle_step/2`. In `cosmo_host/native/cosmo_redact/src/lib.rs`, check minimum-length thresholds, boundary and exemption helpers, pass ordering, length and newline preservation, idempotence, and the bounded scans intended to keep passes linear.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/fs.rs`
- `cosmo_host/native/cosmo_native/src/journal.rs`
- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
