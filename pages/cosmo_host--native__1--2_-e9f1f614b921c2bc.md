<!-- openwiki:v1 {"module":"cosmo_host/native (1/2)","sourcesHash":"9a0f4388f14b894739912e0ddf814b8d6230760a4e69c9f3e2b040880b6b88bd","sourceSha":"781ec6260fb74698098067ffc0787277ce26777c","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_agentos_port/examples/probe.rs","cosmo_host/native/cosmo_agentos_port/src/lib.rs","cosmo_host/native/cosmo_agentos_port/src/main.rs","cosmo_host/native/cosmo_agentos_port/src/path.rs","cosmo_host/native/cosmo_agentos_port/src/protocol.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/storefront_compliance/src/lib.rs","cosmo_host/native/storefront_match/src/lib.rs","cosmo_host/native/storefront_tags/src/lib.rs"]} -->
# cosmo_host/native (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase implements Rust NIF crates for PDF composition, agent VM hosting, secret redaction, and storefront rule evaluation, plus a standalone port process bridging Elixir to an agentOS VM.

Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers `Elixir.CosmoHost.Books.Native` via `rustler::init!`, exporting DirtyCpu NIFs `compose_pdf`, `preflight_pdf`, `variation_distance`, `art_stats`, and `colour_scan`; `scan_stats`, `escape_pdf_text`, `push_winansi`, and `count_occurrences` are crate-internal.
- `cosmo_host/native/cosmo_agentos_port/src/lib.rs` exports `vm_config`, `boot`, `SHARED_MOUNT` (`"/shared"`), and re-exports `guest_path`/`PathError` from `cosmo_host/native/cosmo_agentos_port/src/path.rs`; `cosmo_host/native/cosmo_agentos_port/src/protocol.rs` exports `Request`, `Encoding`, `read_frame`, `write_frame`, `failure`, `handle`, and constants `MAX_FRAME`/`MAX_CONTENT`. `cosmo_host/native/cosmo_agentos_port/src/main.rs` is the binary entry point parsing `--shared`/`--sidecar`/`--software` and serving frames on stdin/stdout; `cosmo_host/native/cosmo_agentos_port/examples/probe.rs` is a `cargo run --example` executable exercising `boot`/`vm_config` directly.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers `Elixir.CosmoHost.Agent.Redact` with one NIF, `scrub`.
- `cosmo_host/native/storefront_compliance/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Compliance` with `derive_tier`, `gate_arithmetic`, `evaluate_checklist`, `checklist_template`, `screen_text`, `ddp_flag`, `condition_guard`, all delegating to an internal `engine` module via `wrap`.
- `cosmo_host/native/storefront_match/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Match` with `normalise_row`, `match_score`, `moq_reality`, `chargeable_weight`, `title_similarity`, `image_phash`, `hamming`.
- `cosmo_host/native/storefront_tags/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Tags` with `facet_match`, `bundle_pairs`, `variation_gaps`, `vocabulary`.

Contracts

- `books_compose`: `compose_pdf` rejects non-positive page size or page count outside `1..=900` (`MAX_PAGES`); invalid JSON returns `rustler::Error::Term`. `escape_pdf_text` escapes `(`, `)`, `\`, maps `/` to `\057`, replaces control characters and newlines with spaces, transcodes via `push_winansi` (non-WinAnsi characters become `?`), and truncates to `MAX_TEXT_BYTES` (4000) at a char boundary. `preflight_pdf` counts pages as occurrences of `/Type /Page` minus `/Type /Pages`, parses only the first `/MediaBox` (48 chars), and fails on size mismatch over 1.5 pt or missing `/BaseFont`. `variation_distance` returns Jaccard distance over string sets, `0.0` for empty union. `art_stats` errors on empty raster; `colour_scan` errors on non-positive geometry or `width*height != raster length`, and `scan_stats` always emits `"scanner_passes_art": false` and `"verdict": "flagged_for_human_qa"`.
- `cosmo_agentos_port`: `guest_path` rejects paths over 4096 bytes (`TooLong`), containing NUL (`Nul`), starting with `/` (`Absolute`), or containing empty/`.`/`..` segments (`Traversal`); empty input returns `SHARED_MOUNT` itself. `protocol::run` rejects empty target paths for `Read`/`Write`/`Move`/`Remove` but `List`/`Stat` accept them. `read_frame` rejects frames over `MAX_FRAME` (4 MiB); `decode_content` rejects content over `MAX_CONTENT` (1 MiB); `Exec` clamps timeout to `1..=120_000` ms.
- `cosmo_redact`: `redact` returns `None` when nothing is masked, in which case `scrub` returns the input `Binary` unchanged. `Buf::mask` replaces bytes with `*` except `\n`, `\r`, and existing `*`.
- `storefront_compliance`: engine functions return `Err(String)` on missing or mistyped fields, which `wrap` converts to `{"error": ...}` JSON rather than a NIF error. `derive_tier` returns `receipt_only` for receipt-class kinds and for any invoice failing a criterion, including `units_on_doc <​= 0` or `units_needed <​= 0`. `evaluate_checklist` yields `fail` if any item fails, else `incomplete` if any item is not `pass`-with-evidence, else `pass`.
- `storefront_match`: `validate_code` returns `Some("ean13")`/`Some("upca")` only when length and check digit verify. `chargeable_weight` errors on non-positive `weight_grams` or non-positive-integer `dims_cm` entries.
- `storefront_tags`: `subject_tags` silently skips assignment records with empty `subject`, `facet`, or `tag`. `bundle_pairs` skips self-pairs, missing counterparts, and any pair where either side carries `bundle_ineligible`.

Connections

- All NIF crates depend on `rustler` and `serde_json`; `books_compose` and `cosmo_redact` also use `rustler::{Binary, Env, NewBinary}` for binary terms. `cosmo_agentos_port` depends on `agentos_client` (`AgentOs`, `AgentOsConfig`, permission/limit types, `SoftwareSource`) and `base64`; its framing matches Erlang's `packet: 4` port option. `probe.rs` additionally reads `/proc` directly via `std::fs`. No Elixir caller code is shown in these sources; callers are identified only by the `rustler::init!` module names.

Review notes

- In `books_compose`, check the per-page object numbering (`content_obj = 5 + objects.len() - 3`) against the catalog/pages/font objects pushed before the loop, and confirm `escape_pdf_text` ordering: escaping happens before truncation, so octal escapes can be split at the 4000-byte cut.
- In `preflight_pdf`, page counting is substring-based over the raw bytes; any change to how `compose_pdf` writes `/Type` strings, or unescaped user text reaching the stream, changes counts.
- In `cosmo_agentos_port`, `vm_config` sets `fs` to `Allow` while `guest_path` is the only path restriction in this code; check both together when either changes. `protocol.rs` `Write` creates parent directories recursively inside the guest before writing.
- In `cosmo_redact`, the three passes (`private_keys`, `tokens`, `named_values`) each read `buf.bytes()`, which reflects earlier masking; reordering or adding a pass changes later passes' inputs. Several helpers carry explicit linear-scan bounds (`SUFFIX`, `color_ends` 32-byte window).
- In `storefront_compliance` and `storefront_match`, several behaviours are hardcoded constants in code (`RECEIPT_CLASS`, `DISEASE_CLAIMS`, `RESTRICTED_KEYWORDS`, score weights `0.6`/`0.4`, thresholds `0.85`/`0.60`, volumetric divisors `6`/`5`); changing them changes verdicts with no config input.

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
