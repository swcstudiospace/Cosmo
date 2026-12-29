<!-- openwiki:v1 {"module":"cosmo_host/native/storefront_margin","sourcesHash":"27e355a794c3ce2173fbdcffadd1319fccc749287c909adb4583c831a555b053","sourceSha":"6f53eb79a8cce02de0bdfc2223a67254b7de3bfb","sources":["cosmo_host/native/storefront_margin/src/engine.rs","cosmo_host/native/storefront_margin/src/lib.rs","cosmo_host/native/storefront_margin/src/tables.rs","cosmo_host/native/storefront_margin/src/tests.rs"]} -->
# cosmo_host/native/storefront_margin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a Rust NIF crate that computes the Australian landed cost, sell-side fees, net margin, and pass/kill/gated verdict for a storefront product from a JSON request.

## Interface

- `cosmo_host/native/storefront_margin/src/lib.rs` exports Rustler NIFs registered for `Elixir.CosmoHost.Storefront.Native.Margin`: `evaluate`, `fees_estimate`, and `fee_tables`. Each takes JSON strings where applicable and always returns a JSON string, wrapping engine errors as `{"error": "..."}`.
- `cosmo_host/native/storefront_margin/src/engine.rs` exposes `ENGINE_VERSION` (`storefront_margin/0.1.0`), `evaluate(request_json)`, and `fees_estimate(request_json)`, both returning `Result<​String, String>`. All other engine functions are private.
- `cosmo_host/native/storefront_margin/src/tables.rs` exposes `FEE_TABLE_VERSION`, `FEE_TABLE_SOURCE`, `AGED_SURCHARGE_CENTS_PER_M3`, and the functions `referral_fee_cents`, `fba_fee_cents`, `storage_rate_cents_per_m3`, `ipc_cents`, `biosecurity_cents`, and `round_div`.
- `cosmo_host/native/storefront_margin/src/tests.rs` calls `engine::evaluate` directly, bypassing the NIF layer.

## Contracts

- Missing fields, wrong JSON types, and malformed JSON produce errors naming the dotted input path, for example `border.broker_cents` or `sell.removal_cents_per_unit`. `evaluate` in `cosmo_host/native/storefront_margin/src/lib.rs` converts these to the `error` JSON form rather than propagating them.
- `validate_ranges` in `cosmo_host/native/storefront_margin/src/engine.rs` requires a positive `fx.rate_micros` and `goods.price_cents`, basis-point fields within `0..=10000`, and non-negative broker, port/local, freight, QC, prep, removal, and disposal amounts. `units` and `weight_grams_per_unit` must be positive.
- `dims_cm`, when present, must be exactly three positive integers; any other shape or entry type is an error in both `chargeable_grams` and the FBA weight calculation in `sell_side`.
- Freight quotes require `source`, `quoted_at`, and a `basis` of `per_kg`, `per_cbm`, `per_unit`, or `per_shipment`; other bases are errors.
- Money lines are rounded via `round_div` in `cosmo_host/native/storefront_margin/src/tables.rs`, which rounds halves away from zero, and totals sum those rounded lines. Goods convert at the rail-adjusted FX rate; freight and QC convert at the quoted rate.
- Customs value at or below 100,000 cents yields zero duty, import GST, IPC, and biosecurity. Above that threshold, duty uses `duty.rate_bp + anti_dumping_bp`, or only `anti_dumping_bp` when `coo_in_hand` is true, and import GST is one tenth of customs value plus duty, freight, and insurance.
- When `gst_registered` is false, import GST is added to the economic total and cash equals economic; when true, import GST is added only to cash.
- Unknown referral categories, FBA tier/weight/price combinations with no table row, and unknown storage seasons return errors rather than substitute values, unless `sell.fees_override` supplies both referral and FBA cents, which are then labelled `spapi_estimate`.
- Without `sell`, `evaluate` returns verdict `landed_only`. With `sell`, kill rules 1–6 accumulate in `rules_fired` in order, the first determines `kill_rule`, rule 6 fires only when unstressed rules 2–4 passed but the FX-stressed recomputation fails one of them, and an unchecked compliance state for a mandatory-standard class yields `gated` only when no kill rule fired.

## Connections

- `cosmo_host/native/storefront_margin/src/engine.rs` depends on `crate::tables` for all fee, border-charge, and rounding arithmetic, and on `serde_json` for parsing and building output.
- `cosmo_host/native/storefront_margin/src/lib.rs` depends on `engine`, `tables`, `rustler`, and `serde_json`; it declares `mod engine`, `mod tables`, and a test-only `mod tests`.
- No file or network I/O appears in the functions shown; input and output cross the boundary as strings.

## Review notes

- Check any change to `cosmo_host/native/storefront_margin/src/tables.rs` against the literal referral, FBA, storage, and border data duplicated in `fee_tables` in `cosmo_host/native/storefront_margin/src/lib.rs`, and confirm `FEE_TABLE_VERSION` is updated consistently.
- Check boundary values at 100,000 cents customs value, at the IPC bands in `ipc_cents`, and at FBA weight and price-band edges in `fba_fee_cents`, since several thresholds use inclusive comparisons.
- Check both dimensional-weight paths when `dims_cm` handling changes: divisor 6 for air and 5 for courier in `chargeable_grams`, and the `vol * 1_000 / 4_000` parcel calculation in `sell_side`.
- Verify that new required inputs are added to both extraction and `validate_ranges`, and that error messages name the exact field, matching the tests in `cosmo_host/native/storefront_margin/src/tests.rs`.
- Re-run the worked-example tests after arithmetic changes; they assert exact per-unit cents, referral and FBA cents, verdicts, and `rules_fired` contents.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/storefront_margin/src/engine.rs`
- `cosmo_host/native/storefront_margin/src/lib.rs`
- `cosmo_host/native/storefront_margin/src/tables.rs`
- `cosmo_host/native/storefront_margin/src/tests.rs`
