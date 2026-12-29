<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"f83bfe6cde79aaf2d8ea8a9525f390b42ed0775d65c5961f58bb52064e6baaad","sourceSha":"a0813389ea11e980ab5ae2062b95bbb45b9dd73a","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_agentos_port/examples/probe.rs","cosmo_host/native/cosmo_agentos_port/src/lib.rs","cosmo_host/native/cosmo_agentos_port/src/main.rs","cosmo_host/native/cosmo_agentos_port/src/path.rs","cosmo_host/native/cosmo_agentos_port/src/protocol.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides the Rust native components used by the host: PDF composition and inspection, secret redaction, an agentOS sidecar port, and a Solana witness program.

## Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers the DirtyCpu NIFs `compose_pdf`, `preflight_pdf`, `variation_distance`, and `art_stats` under `Elixir.CosmoHost.Books.Native`. `compose_pdf` takes a JSON page spec and returns PDF bytes as a binary; `preflight_pdf` takes PDF bytes and a JSON profile and returns a JSON verdict string; `variation_distance` takes two JSON token arrays and returns `f64`; `art_stats` takes raster bytes and returns a JSON string.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers the DirtyCpu NIF `scrub` under `Elixir.CosmoHost.Agent.Redact`; it takes a binary and returns a binary.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs` exports `SHARED_MOUNT`, `vm_config`, `boot`, `guest_path`, and `PathError`. `cosmo_host/native/cosmo_agentos_port/src/main.rs` is a binary taking `--shared <​dir> --sidecar <​binary> [--software <​file>]...`, boots one VM, then serves length-prefixed frames from stdin to stdout. `cosmo_host/native/cosmo_agentos_port/examples/probe.rs` exercises `boot`, file read/write, directory listing, and process execution against a shared folder.
- `cosmo_host/native/cosmo_agentos_port/src/protocol.rs` exports `MAX_FRAME`, `MAX_CONTENT`, `read_frame`, `write_frame`, `failure`, `handle`, and the `Request` enum with `list`, `stat`, `read`, `write`, `move`, `remove`, and `exec` operations.
- `cosmo_host/native/witness_program/src/lib.rs` exports a Solana `entrypoint!` `process_instruction` handler.

## Contracts

- In `cosmo_host/native/books_compose/src/lib.rs`, `compose_pdf` rejects non-positive page dimensions, empty page lists, more than 900 pages, and malformed JSON. Text is escaped for `(`, `)`, `\`, and `/` (as `\057`), newlines and control characters become spaces, non-WinAnsi characters become `?`, and escaped output is truncated to 4000 bytes on a char boundary. Pages emit MediaBox and BleedBox at the full size, TrimBox inset by bleed, and stop adding text lines once `y` falls below the frame inset. `preflight_pdf` counts pages as occurrences of `/Type /Page` minus `/Type /Pages`, checks only the first `/MediaBox` against the profile within 1.5 pt, requires a `%PDF` header and a `/BaseFont`, and reports `image_dpi` as `not_applicable_no_raster_images` when no `/Subtype /Image` occurs, otherwise `unchecked`. `variation_distance` builds string sets from the two arrays (non-strings dropped, non-arrays treated as empty) and returns `0.0` for an empty union. `art_stats` rejects empty input, computes mean, variance, and dark-pixel ratio, and always returns verdict `flagged_for_human_qa`.
- In `cosmo_host/native/cosmo_redact/src/lib.rs`, `scrub` returns the input term itself when nothing is masked; otherwise every masked byte becomes `*` except `\n` and `\r`, preserving length and line breaks. Masking runs in three passes over one buffer — private keys, prefixed tokens, then context-named values — matching PEM markers, token prefixes such as `github_pat_`, `sk-`, `AKIA`/`ASIA`, `AIza`, and JWT shapes, bearer headers, URL passwords, and assignment forms.
- In `cosmo_host/native/cosmo_agentos_port/src/path.rs`, `guest_path` maps an empty relative path to `/shared`, rejects paths over 4096 bytes, paths containing NUL, absolute paths, and any `/`-separated segment that is empty, `.`, or `..`.
- In `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`, frames are four-byte big-endian length-prefixed and capped at 4 MiB; file content is capped at 1 MiB per read or write; list output is sorted, drops `.` and `..`, and caps at 1000 entries with a `truncated` flag; exec output is capped at 256 KiB with timeout clamped to 1–120000 ms (default 30000) and working directory `/shared`. Mutating and reading operations reject an empty path via `target`, while `list` and `stat` accept it as the shared folder itself. Unknown operations and unknown fields are rejected by serde. Oversized replies are replaced with a failure frame.
- In `cosmo_host/native/cosmo_agentos_port/src/lib.rs`, `vm_config` mounts only the given host directory at `/shared` read-write, denies network and host-function permissions, allows filesystem, child-process, process, and environment permissions, and limits the VM to 64 processes and 256 open file descriptors.
- In `cosmo_host/native/witness_program/src/lib.rs`, `process_instruction` ignores program id and accounts, logs `cosmo-witness-anchor`, emits the instruction data via `sol_log_data`, and returns `Ok(())` for any input.

## Connections

- `cosmo_host/native/books_compose/src/lib.rs` and `cosmo_host/native/cosmo_redact/src/lib.rs` depend on `rustler` for NIF binding; the former also uses `serde_json`.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs`, `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`, `cosmo_host/native/cosmo_agentos_port/src/main.rs`, and `cosmo_host/native/cosmo_agentos_port/examples/probe.rs` depend on `agentos_client` for VM creation, filesystem, and exec APIs; the protocol layer also uses `base64`, `serde`, and `serde_json`. The frame format in `cosmo_host/native/cosmo_agentos_port/src/protocol.rs` matches Erlang's `packet: 4` port framing.
- `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program`.

## Review notes

- Changes to `escape_pdf_text` or the object layout in `cosmo_host/native/books_compose/src/lib.rs` affect both generated bytes and `preflight_pdf` counting; check the tests covering `/Type /Page` forgery, WinAnsi transcoding, and char-boundary truncation.
- Changes to `cosmo_host/native/cosmo_redact/src/lib.rs` should preserve length, newline counts, and idempotence under a second scrub, and should be checked against the non-secret cases the tests leave untouched.
- Changes to `guest_path`, the `target` guard, frame and content limits, or `vm_config` permissions in `cosmo_host/native/cosmo_agentos_port/src/path.rs`, `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`, and `cosmo_host/native/cosmo_agentos_port/src/lib.rs` widen or narrow what a caller can reach inside `/shared`; check traversal, truncation flags, and boot-failure behaviour in `cosmo_host/native/cosmo_agentos_port/src/main.rs`, which keeps answering requests with a failure reply when boot fails.
- Changes to `cosmo_host/native/witness_program/src/lib.rs` should be checked for what is logged versus stored, since the handler writes nothing to accounts.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/books_compose/src/lib.rs`
- `cosmo_host/native/cosmo_agentos_port/examples/probe.rs`
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs`
- `cosmo_host/native/cosmo_agentos_port/src/main.rs`
- `cosmo_host/native/cosmo_agentos_port/src/path.rs`
- `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
