<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"7e253b40f00e2232f427dfad590664be1e6276785d02737ee2c237579491dd9f","sourceSha":"17e3dbda96490677a8c43170e48cf315880eb7d1","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/storefront_compliance/src/lib.rs","cosmo_host/native/storefront_match/src/lib.rs","cosmo_host/native/storefront_tags/src/lib.rs","cosmo_host/native/storefront_upsell/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides Rust NIF crates for PDF composition and scanning, secret redaction, and storefront rule arithmetic, plus a Solana program that logs instruction data.

## Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers `Elixir.CosmoHost.Books.Native` with `compose_pdf/2`, `preflight_pdf/2`, `variation_distance/2`, `art_stats/1`, and `colour_scan/5`, all `DirtyCpu`. Helper `scan_stats/5` is internal and exercised directly by tests.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers `Elixir.CosmoHost.Agent.Redact` with `scrub/2`, returning the original `Binary` when `redact/1` returns `None`, otherwise a copied binary.
- `cosmo_host/native/storefront_compliance/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Compliance` with `derive_tier/1`, `gate_arithmetic/1`, `evaluate_checklist/1`, `checklist_template/0`, `screen_text/1`, `ddp_flag/1`, and `condition_guard/1`. Each wraps an `engine::*` function returning `Result<​String, String>`.
- `cosmo_host/native/storefront_match/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Match` with `normalise_row/1`, `match_score/1`, `moq_reality/1`, `chargeable_weight/1`, `title_similarity/2`, `image_phash/1`, and `hamming/2`.
- `cosmo_host/native/storefront_tags/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Tags` with `facet_match/1`, `bundle_pairs/1`, `variation_gaps/1`, and `vocabulary/0`.
- `cosmo_host/native/storefront_upsell/src/lib.rs` registers `Elixir.CosmoHost.Storefront.Native.Upsell` with `sns_forecast/1`, `aplus_forecast/1`, `bundle_forecast/1`, `coupon_forecast/1`, and `overlap_check/1`.
- `cosmo_host/native/witness_program/src/lib.rs` exports Solana `entrypoint!(process_instruction)`, ignoring program id and accounts.

## Contracts

- In `cosmo_host/native/books_compose/src/lib.rs`, `compose_pdf` errors on invalid JSON or when width/height are non-positive or page count is outside `1..=900`. It emits objects 1-3 as catalog, pages, and Helvetica font, then page/content pairs, with `MediaBox` and `BleedBox` at full size and `TrimBox` offset by bleed. `escape_pdf_text` escapes `(`, `)`, `\`, maps `/` to `\057`, replaces control characters and line breaks with spaces, transcoding non-ASCII via `push_winansi` to octal escapes or `?`, and truncates at 4,000 bytes on a char boundary. `preflight_pdf` counts `/Type /Page` minus `/Type /Pages`, parses only the first `/MediaBox` within 48 characters, and returns `ok` only when its `failures` list is empty. `colour_scan` errors unless dimensions and placed sizes are positive and raster length equals `width * height`; `scan_stats` always sets `scanner_passes_art: false` and `verdict: flagged_for_human_qa`, flagging effective DPI below 300 and defined grey, isolated-pixel, short-run, and small-component ratios. `variation_distance` returns `0.0` for empty union, otherwise `1 - intersection/union` over string sets.
- In `cosmo_host/native/cosmo_redact/src/lib.rs`, `redact` runs `private_keys`, `tokens`, then `named_values` over one buffer, masking bytes to `*` except `\n`, `\r`, and existing `*`, preserving length. Token spans require minimum lengths and, for several prefixes, `boundary` checks; named values apply length, digit, reference, and identifier-shape exemptions visible in `Unquoted::secret` and `assignment`.
- In `cosmo_host/native/storefront_compliance/src/lib.rs`, wrapped functions return `{"error": ...}` JSON instead of raising. `derive_tier` returns `invoice_grade` only for `doc_kind: invoice` with all five booleans true and `units_on_doc >= units_needed` with both positive; receipt-class and other kinds return `receipt_only`. `evaluate_checklist` yields `fail` if any item fails, else `incomplete` if any item is not `pass` or lacks `evidence_ref`, else `pass`. `screen_text` matches lowercased word sequences or joined single words. `ddp_flag` requires DDP plus both booleans; `condition_guard` allows New only for `factory_new` with `opened` and `damaged` false.
- In `cosmo_host/native/storefront_match/src/lib.rs`, `validate_code` verifies EAN-13 and UPC-A check digits. `match_score` gives 1.0 for exact validated codes, otherwise `0.6 * title + 0.4 * image` or title alone, with verdicts at 0.85 and 0.60. `chargeable_weight` rejects non-positive grams and non-integer or non-positive dimensions, using volumetric divisors 6 for `air` and 5 for `courier` on the integer product.
- In `cosmo_host/native/storefront_tags/src/lib.rs`, `facet_match` requires all `all` tags, any `any` tag if present, and no `none` tags, skipping assignments with empty subject, facet, or tag. `bundle_pairs` excludes self-pairs, missing partners, and `bundle_ineligible` subjects on either side.
- In `cosmo_host/native/storefront_upsell/src/lib.rs`, `sns_forecast` errors without a non-empty `retention_curve`; `aplus_forecast` rejects `lift_bp` outside `300..=1000`; `bundle_forecast` requires 2-5 components, discount 100-500 bp, and attach plus cannibalised shares at most 10,000 bp, setting `refused` when naive net is positive and true net is not; `overlap_check` rejects discounts outside `0..=10000` bp and blocks when post-stack margin is below the floor.

## Connections

All NIF crates depend on `rustler` and, except `cosmo_host/native/cosmo_redact/src/lib.rs`, on `serde_json`; `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program` and calls `sol_log_data` and `msg!`. Input and output for storefront crates are JSON strings, except typed scalars and binaries in `storefront_match` and `books_compose`.

## Review notes

- Check `books_compose` object numbering and `content_obj` arithmetic against page count, `escape_pdf_text` ordering for `/` and delimiters, and `count_occurrences` behaviour on overlapping or user-supplied bytes.
- Check `cosmo_redact` pass ordering, `boundary` and `color_ends` bounds, and exemption helpers (`reference`, `env_name`, `snake_name`, `type_name`, `camel_name`) for inputs that change masking length or leave spans unmasked; note some token branches in the provided source contain redaction placeholders and were described only as shown.
- Check threshold and rounding changes in `storefront_upsell` (`round_div`, bp ranges, margin cost `stacked_bp * 11 / 10`) and integer multiplication in `storefront_match` volumetric weight and `storefront_upsell` forecasts.
- Check `storefront_compliance` receipt-class list and checklist default `not_checked` handling, and `storefront_tags` sorting, deduplication, and pair ordering. For `witness_program`, check that `process_instruction` returns `Ok(())` for empty and non-empty instruction data.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/books_compose/src/lib.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/storefront_compliance/src/lib.rs`
- `cosmo_host/native/storefront_match/src/lib.rs`
- `cosmo_host/native/storefront_tags/src/lib.rs`
- `cosmo_host/native/storefront_upsell/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
