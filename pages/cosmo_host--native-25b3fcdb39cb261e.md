<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"ebbf07f4f3b8975b272608f65cf9e43939fc7a2af22e85ad44ba75db0d214393","sourceSha":"6f53eb79a8cce02de0bdfc2223a67254b7de3bfb","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_agentos_port/examples/probe.rs","cosmo_host/native/cosmo_agentos_port/src/lib.rs","cosmo_host/native/cosmo_agentos_port/src/main.rs","cosmo_host/native/cosmo_agentos_port/src/path.rs","cosmo_host/native/cosmo_agentos_port/src/protocol.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/storefront_compliance/src/lib.rs","cosmo_host/native/storefront_match/src/lib.rs","cosmo_host/native/storefront_tags/src/lib.rs","cosmo_host/native/storefront_upsell/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides Rust native components for PDF composition and inspection, secret redaction, storefront rule arithmetic, an agentOS VM port, and a Solana witness program.

Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers `Elixir.CosmoHost.Books.Native` and exports `compose_pdf`, `preflight_pdf`, `variation_distance`, and `art_stats`, all with `schedule = "DirtyCpu"`. Internal helpers include `escape_pdf_text`, `push_winansi`, `fnum`, and `count_occurrences`.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers `Elixir.CosmoHost.Agent.Redact` and exports `scrub`; `redact` and its three passes are internal.
- `cosmo_host/native/storefront_compliance/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Compliance` and exports `derive_tier`, `gate_arithmetic`, `evaluate_checklist`, `checklist_template`, `screen_text`, `ddp_flag`, and `condition_guard`, each delegating to `engine` via `wrap`.
- `cosmo_host/native/storefront_match/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Match` and exports `normalise_row`, `match_score`, `moq_reality`, `chargeable_weight`, `title_similarity`, `image_phash`, and `hamming`.
- `cosmo_host/native/storefront_tags/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Tags` and exports `facet_match`, `bundle_pairs`, `variation_gaps`, and `vocabulary`.
- `cosmo_host/native/storefront_upsell/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Upsell` and exports `sns_forecast`, `aplus_forecast`, `bundle_forecast`, `coupon_forecast`, and `overlap_check`.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs` exports `SHARED_MOUNT`, `vm_config`, `boot`, and re-exports `guest_path` and `PathError` from `cosmo_host/native/cosmo_agentos_port/src/path.rs`; `cosmo_host/native/cosmo_agentos_port/src/protocol.rs` exports `MAX_FRAME`, `MAX_CONTENT`, `Request`, `Encoding`, `read_frame`, `write_frame`, `failure`, and `handle`. `cosmo_host/native/cosmo_agentos_port/src/main.rs` is a binary taking `--shared`, `--sidecar`, and repeated `--software`. `cosmo_host/native/cosmo_agentos_port/examples/probe.rs` exercises `boot`, `vm_config`, and `SHARED_MOUNT` directly.
- `cosmo_host/native/witness_program/src/lib.rs` registers a Solana `entrypoint!` whose `process_instruction` ignores program id and accounts, emits a fixed message and `sol_log_data` of the instruction data, and returns `Ok(())`.

Contracts

- In `cosmo_host/native/books_compose/src/lib.rs`, `compose_pdf` rejects non-positive page dimensions, zero pages, or more than `MAX_PAGES` (900) pages, and invalid JSON, with `rustler::Error::Term`. Escaped text is capped at `MAX_TEXT_BYTES` (4000) on a char boundary; `(`, `)`, `\`, and `/` are escaped, control characters and line breaks become spaces, and characters without a WinAnsi mapping become `?`. Text lines stop when `y` falls below `inset + 12.0`. `preflight_pdf` derives page count as occurrences of `/Type /Page` minus `/Type /Pages`, reads only the first `/MediaBox` (48 characters), allows 1.5pt tolerance, checks for `/BaseFont`, and returns `ok` only when its failures list is empty. `variation_distance` uses string elements of JSON arrays as sets, returns `0.0` for empty union, otherwise `1.0 - intersection/union`. `art_stats` errors on an empty raster and otherwise always returns verdict `flagged_for_human_qa` with mean, variance, dark ratio (bytes `<​ 128`), and a `grey_wash_suspect` boolean.
- Storefront NIF wrappers other than `books_compose` and `cosmo_redact` convert engine `Err` values into a JSON `{"error": ...}` string via `wrap` rather than raising. Engine field helpers distinguish missing keys from wrong types with distinct messages. Several spans in `cosmo_host/native/cosmo_redact/src/lib.rs` are shown as `[redacted]`, so their exact logic is not described here.
- In `cosmo_host/native/cosmo_agentos_port/src/path.rs`, `guest_path` rejects paths over 4096 bytes, containing NUL, starting with `/`, or containing empty, `.`, or `..` segments; an empty string maps to `/shared`. In `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`, `read_frame` returns `None` on clean EOF, errors on frames over `MAX_FRAME` (4 MiB), and `write_frame` substitutes a failure reply when the serialized reply exceeds `MAX_FRAME`. `Request` uses `deny_unknown_fields`. Mutating and read operations reject an empty path via `target`, while `List` and `Stat` pass the path to `guest_path` directly. `Read` fetches at most `MAX_CONTENT` (1 MiB), `Write` rejects decoded content over `MAX_CONTENT`, `List` truncates at 1000 entries, and `Exec` clamps timeout to 1..=120000 ms (default 30000) with output capture capped at 256 KiB.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs` and `cosmo_host/native/cosmo_agentos_port/src/main.rs` both carry `#![forbid(unsafe_code)]`. `vm_config` mounts only the given host directory at `/shared` read-write, sets network and host-function permissions to deny, filesystem, child-process, process, and env to allow, and caps processes at 64 and open file descriptors at 256.

Connections

- The Elixir-facing crates depend on `rustler`, `serde_json`, and, where typed request structs are used, `serde`. `cosmo_host/native/cosmo_agentos_port/src/protocol.rs` also depends on `base64` and on `agentos_client` types; `cosmo_host/native/cosmo_agentos_port/src/lib.rs` and `cosmo_host/native/cosmo_agentos_port/src/main.rs` depend on `agentos_client` for `AgentOs`, configuration, and software sources.
- `cosmo_host/native/cosmo_agentos_port/src/main.rs` frames traffic as a four-byte big-endian length prefix, matching Erlang `packet: 4` as described in `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`; on VM boot failure it still answers each request with `failure`.
- `cosmo_host/native/witness_program/src/lib.rs` depends only on `solana_program` in the shown source.

Review notes

- When `compose_pdf` object numbering changes, recheck the kids list (`4 + i * 2`), the per-page content object computation (`5 + objects.len() - 3`), and the xref/trailer counts together; they are computed independently.
- Check any change to `escape_pdf_text` against the existing tests for `/` escaping, WinAnsi transcoding, parenthesis handling, and multibyte truncation, since preflight page counting relies on literal `/Type /Page` not appearing in text streams.
- In `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`, verify that every new operation routes paths through `guest_path` or `target`; `Exec` passes its command string to the VM unchanged with working directory set to `SHARED_MOUNT`.
- In `cosmo_host/native/storefront_upsell/src/lib.rs`, review `round_div` rounding and every basis-point range check together with the multiplication sites, and in `cosmo_host/native/storefront_match/src/lib.rs` recheck `validate_code` digit filtering against inputs containing letters or spaces.
- For `cosmo_host/native/cosmo_redact/src/lib.rs`, preserve the byte-length and newline invariants asserted by its test helper `masked`, and confirm the three passes remain ordered private keys, tokens, then named values.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/books_compose/src/lib.rs`
- `cosmo_host/native/cosmo_agentos_port/examples/probe.rs`
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs`
- `cosmo_host/native/cosmo_agentos_port/src/main.rs`
- `cosmo_host/native/cosmo_agentos_port/src/path.rs`
- `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/storefront_compliance/src/lib.rs`
- `cosmo_host/native/storefront_match/src/lib.rs`
- `cosmo_host/native/storefront_tags/src/lib.rs`
- `cosmo_host/native/storefront_upsell/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
