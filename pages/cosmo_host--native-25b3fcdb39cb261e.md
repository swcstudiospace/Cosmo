<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"947761999bf2006705a6446c0b02a172ad4dedd403dbcb2e7850544589660ce4","sourceSha":"d7664575373dfaab7b196ac0ce8cb5a5ca157100","sources":["cosmo_host/native/books_compose/src/lib.rs","cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/native` provides two Rustler NIF libraries for PDF composition and secret redaction, plus a Solana program that logs instruction data.

## Interface

- `cosmo_host/native/books_compose/src/lib.rs` registers `Elixir.CosmoHost.Books.Native` via `rustler::init!` and exports four `DirtyCpu` NIFs: `compose_pdf(env, spec_json) -> Binary`, `preflight_pdf(pdf, profile_json) -> String`, `variation_distance(a_json, b_json) -> f64`, and `art_stats(raster) -> String`. Internal helpers include `escape_pdf_text`, `push_winansi`, `fnum`, and `count_occurrences`; in-source tests call the helpers directly.
- `cosmo_host/native/cosmo_redact/src/lib.rs` registers `Elixir.CosmoHost.Agent.Redact` and exports one `DirtyCpu` NIF, `scrub(env, data) -> Binary`, backed by the internal function `redact`.
- `cosmo_host/native/witness_program/src/lib.rs` registers `process_instruction` through Solana's `entrypoint!` macro.
- No Elixir callers or on-chain callers are shown in the provided source.

## Contracts

- `compose_pdf` rejects invalid JSON and specs where page width or height is non-positive, the page list is empty, or it exceeds `MAX_PAGES` (900). Missing numeric fields default to `0.0` and a missing page list to empty. It builds a PDF-1.4 byte sequence with a Helvetica Type1 WinAnsi font object, one page and content object per page, `MediaBox`/`BleedBox` set to the full page size, and `TrimBox` offset by bleed. Text is escaped for `(`, `)`, `\`, and `/` (as `\057`), newlines and control characters become spaces, non-WinAnsi characters become `?`, and escaped output is truncated to `MAX_TEXT_BYTES` (4000) on a character boundary. Only lines that fit above the lower inset are emitted.
- `preflight_pdf` rejects invalid profile JSON. It records failures for a missing `%PDF` header, page count outside `page_min..page_max`, a first-`MediaBox` size differing from the profile by more than 1.5pt or being zero, and a missing `/BaseFont`. Page count is computed as occurrences of `/Type /Page` minus occurrences of `/Type /Pages`. The verdict JSON reports `ok` only when the failure list is empty, plus page count, box dimensions, font status, raster-image count, and an `image_dpi` field set by whether any `/Subtype /Image` occurs.
- `variation_distance` parses two JSON arrays into `BTreeSet<​String>` values, discarding non-strings and treating a non-array as empty; it returns `0.0` for an empty union, otherwise `1.0 - intersection/union`. Invalid JSON in either argument is an error.
- `art_stats` errors on an empty raster. Otherwise it returns pixel count, mean, variance, ratio of bytes below 128, a `grey_wash_suspect` boolean (`mean > 200.0` and dark ratio between 0.02 and 0.35), and the fixed verdict string `flagged_for_human_qa`.
- `scrub` returns the original binary when `redact` finds nothing. `redact` runs three passes in order over the same buffer: private keys, prefixed tokens, then context-named values. Masking replaces bytes with `*` in place, except it leaves `\n`, `\r`, and existing `*` unchanged, so byte length and offsets are preserved by construction.
- `process_instruction` ignores program ID and accounts, logs a fixed message and the instruction data, and returns `Ok(())` unconditionally.

## Connections

- `cosmo_host/native/books_compose/src/lib.rs` depends on `rustler` and `serde_json`.
- `cosmo_host/native/cosmo_redact/src/lib.rs` depends on `rustler` only.
- `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program` for `entrypoint`, `msg`, `sol_log_data`, and account/pubkey types.

## Review notes

- Check changes to object numbering in `compose_pdf`: catalog, pages, and font occupy objects 1–3, and each page's `/Contents` reference is computed from the current object vector length.
- Check `escape_pdf_text` changes against the tests covering `/Type /Page` forgery, multibyte truncation, WinAnsi transcoding, and parenthesis escaping, since preflight counting relies on literal byte sequences.
- Check `preflight_pdf` parsing limits: only the first `/MediaBox` is read, only the following 48 characters are scanned for numbers, and only font presence, not embedding, is detected.
- Check token, key, bearer, URL-password, and assignment rules in `cosmo_host/native/cosmo_redact/src/lib.rs` for length thresholds, word-boundary requirements, identifier/reference exemptions, and the search bounds used to keep scans bounded.
- Check that `variation_distance` set semantics remain intended: duplicate and ordering information in the input arrays is discarded.
- Check any change to the witness program that adds account handling or conditional failure, since the current handler accepts every instruction.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/books_compose/src/lib.rs`
- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
