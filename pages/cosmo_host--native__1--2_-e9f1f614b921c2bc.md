<!-- openwiki:v1 {"module":"cosmo_host/native (1/2)","sourcesHash":"9e02ee37784ae22fff5097d39f9c848c9d5350f7a6c52723776d41ce19363a44","sourceSha":"42aef36726a086582b7e0abb13b02654452c2ba6","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_actors/src/lib.rs","cosmo_host/native/cosmo_actors/src/main.rs","cosmo_host/native/cosmo_actors/src/protocol.rs","cosmo_host/native/cosmo_actors/src/state.rs","cosmo_host/native/cosmo_agentos_port/examples/probe.rs","cosmo_host/native/cosmo_agentos_port/src/lib.rs","cosmo_host/native/cosmo_agentos_port/src/main.rs","cosmo_host/native/cosmo_agentos_port/src/path.rs","cosmo_host/native/cosmo_agentos_port/src/protocol.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/storefront_compliance/src/lib.rs","cosmo_host/native/storefront_match/src/lib.rs","cosmo_host/native/storefront_tags/src/lib.rs"]} -->
# cosmo_host/native (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/native` provides Rust NIFs and sidecar binaries for PDF composition, durable actor state, an agentOS VM port, secret redaction, and storefront rule calculations.

## Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers `compose_pdf`, `preflight_pdf`, `variation_distance`, `art_stats`, and `colour_scan` for `Elixir.CosmoHost.Books.Native`; `scan_stats`, `escape_pdf_text`, and `push_winansi` are internal.
- `cosmo_host/native/cosmo_actors/src/lib.rs` exposes modules `protocol` and `state`. The binary in `cosmo_host/native/cosmo_actors/src/main.rs` runs `serve` or `port --endpoint <​url>`, calling `state::registry` or framing calls through `protocol::handle`.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs` exports `vm_config`, `boot`, `SHARED_MOUNT`, `guest_path`, and `PathError`; its `main.rs` binary and `examples/probe.rs` call these. `protocol::handle` serves one VM.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers `scrub` for `Elixir.CosmoHost.Agent.Redact`.
- `cosmo_host/native/storefront_compliance/src/lib.rs` registers `derive_tier`, `gate_arithmetic`, `evaluate_checklist`, `checklist_template`, `screen_text`, `ddp_flag`, and `condition_guard`; implementations live in an internal `engine`.
- `cosmo_host/native/storefront_match/src/lib.rs` registers `normalise_row`, `match_score`, `moq_reality`, `chargeable_weight`, `title_similarity`, `image_phash`, and `hamming`.
- `cosmo_host/native/storefront_tags/src/lib.rs` registers `facet_match`, `bundle_pairs`, `variation_gaps`, and `vocabulary`.

## Contracts

- Books: `compose_pdf` rejects non-positive page sizes and page counts outside `1..=900`; text is escaped for `(`, `)`, `\`, and `/`, control characters become spaces, non-WinAnsi characters become `?` or octal escapes, and escaped text is truncated at 4,000 bytes on a character boundary. `preflight_pdf` subtracts `/Type /Pages` occurrences from `/Type /Page`, reads only the first `/MediaBox`, compares dimensions within 1.5pt, and checks substring `/BaseFont`. `colour_scan` requires positive geometry and `raster.len() == width*height`; its output always has `scanner_passes_art: false` and `verdict: "flagged_for_human_qa"`. `art_stats` errors on an empty raster and uses the same verdict string.
- Actors: `check_scope`, `check_key`, and `check_value` are applied both in `protocol::Request::check` and actor handlers. List results are clamped to `1..=200`. Only `Put` uses actor creation; other operations map errors containing `actor/not_found` or `actor.not_found` to empty replies.
- AgentOS: `guest_path` rejects absolute paths, NUL bytes, paths over 4,096 bytes, and empty, `.`, or `..` segments. Mutating and read operations additionally reject the empty relative path. The protocol limits frames to 4MiB, file content to 1MiB, directory output to 1,000 entries, and execution timeout to 1–120,000ms.
- Redaction: `redact` runs private-key, prefixed-token, then named-value passes over one buffer; `Buf::mask` replaces bytes with `*` except newline, carriage return, and existing `*`. `scrub` returns the original binary when no mask was produced.
- Compliance: JSON wrapper errors are returned as `{"error": ...}` strings. `derive_tier` returns `invoice_grade` only for `invoice` documents passing all recorded checks, including positive unit coverage. Checklist verdict precedence is `fail`, then `incomplete`, then `pass`; a pass without evidence counts as missing. `ddp_flag` requires DDP plus both booleans. `condition_guard` allows New only for `factory_new`, unopened, undamaged stock.
- Match and tags: `match_score` gives exact validated codes 1.0, otherwise `0.6*title + 0.4*image` or title alone, with verdict thresholds 0.85 and 0.60. Bundle pairs require an eligible anchor and eligible peer, exclude self-pairs, and are sorted and deduplicated.

## Connections

All NIF crates use `rustler` and `serde_json`. Actors depend on `rivetkit`, `anyhow`, `tokio`, and SQLite access through `ctx.sql()`; their port protocol uses 4-byte big-endian length frames capped at 1MiB in `cosmo_host/native/cosmo_actors/src/protocol.rs`. AgentOS depends on `agentos_client` and `base64`; `vm_config` mounts one host directory at `/shared`, denies network and host functions, and sets process and file-descriptor limits.

## Review notes

Check changes to PDF escaping and object numbering together, since `preflight_pdf` counts literal PDF strings. Review any new token or key pattern in `cosmo_redact` for masking length preservation and for interaction with the three pass order. Recheck threshold changes in books, compliance, match, and tags against the JSON field names returned. For actor or agentOS protocol changes, inspect frame-size handling, error-string mapping, timeout behaviour, and path validation on every operation, not only the modified one.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/books_compose/src/lib.rs`
- `cosmo_host/native/cosmo_actors/src/lib.rs`
- `cosmo_host/native/cosmo_actors/src/main.rs`
- `cosmo_host/native/cosmo_actors/src/protocol.rs`
- `cosmo_host/native/cosmo_actors/src/state.rs`
- `cosmo_host/native/cosmo_agentos_port/examples/probe.rs`
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs`
- `cosmo_host/native/cosmo_agentos_port/src/main.rs`
- `cosmo_host/native/cosmo_agentos_port/src/path.rs`
- `cosmo_host/native/cosmo_agentos_port/src/protocol.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/storefront_compliance/src/lib.rs`
- `cosmo_host/native/storefront_match/src/lib.rs`
- `cosmo_host/native/storefront_tags/src/lib.rs`
