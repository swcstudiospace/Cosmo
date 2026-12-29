<!-- openwiki:v1 {"module":"cosmo_host/native (2/2)","sourcesHash":"b3808f052ab7eea5754521d9d846f75e2dc088933808460243f48356c65c36cb","sourceSha":"781ec6260fb74698098067ffc0787277ce26777c","sources":["cosmo_host/native/storefront_upsell/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part contains two independent Rust crates: JSON-in/JSON-out storefront forecast NIFs in `cosmo_host/native/storefront_upsell/src/lib.rs` and a Solana program entrypoint that logs instruction data in `cosmo_host/native/witness_program/src/lib.rs`.

## Interface

- `cosmo_host/native/storefront_upsell/src/lib.rs` registers `sns_forecast`, `aplus_forecast`, `bundle_forecast`, `coupon_forecast`, and `overlap_check` as `#[rustler::nif]` functions under `Elixir.CosmoHost.Storefront.Native.Upsell`. Each takes `request_json: String` and returns `String`.
- The NIFs delegate through `wrap` to same-named `engine` functions returning `Result<​String, String>`; `wrap` passes successful JSON through and converts errors to `{"error": "..."}`. The `#[cfg(test)]` tests call `engine` functions directly. No Elixir caller is shown in the provided source.
- `round_div`, `parse`, `gi`, and `contribution` are internal helpers in `engine`; `parse` parses JSON, `gi` extracts required `i64` fields, and `contribution` computes `revenue_ex_gst_cents - economic_landed_cents - referral_cents - fba_cents - other_deductions_cents`.
- `cosmo_host/native/witness_program/src/lib.rs` registers `process_instruction` via `entrypoint!`. It ignores `_program_id` and `_accounts`, emits a fixed log message and `instruction_data` via `sol_log_data`, and returns `Ok(())`.

## Contracts

- Invalid JSON and any missing or non-integer required field produce an `Err` in `engine`, surfaced by the NIFs as an `error` JSON object. `gi` uses `as_i64()`, so floats, strings, and out-of-`i64`-range numbers are treated as missing/invalid.
- `round_div` performs integer division with rounding based on `2 * r.abs() >= denom`, moving the quotient away from zero for negative numerators. All shown call sites pass positive denominators of `10_000`, `11`, or `10`.
- `sns_forecast` requires a non-empty `retention_curve` array of integers. It computes seller funding as `round_div(price_cents * seller_funding_bp, 10_000)`, sets `amazon_funding_bp` to `500` when `items_in_delivery >= 5` and otherwise `0`, sums curve entries as expected orders, and outputs the curve under `assumptions`.
- `aplus_forecast` rejects `lift_bp` outside `300..=1_000`. Baseline and incremental orders are each rounded through `round_div(..., 10_000)`, and forecast net is `incremental_orders * contribution`.
- `bundle_forecast` requires 2–5 components, `discount_bp` in `100..=500`, and `attach_share_bp + cannibalised_share_bp <​= 10_000`. Bundle revenue ex-GST is `round_div(bundle_price * 10, 11)`; bundle costs charge referral once on the discounted bundle price plus each component's `fba_cents`, `economic_landed_cents`, and `other_deductions_cents`. It returns `refused: true` only when `naive_net > 0 && true_net <​= 0`; refusal is an output field, not an error. `refusal_reason` is an empty string when not refused.
- `coupon_forecast` validates only `discount_bp` in `0..=10_000`; fee is `fee_fixed_cents + round_div(attributed_sales_cents * fee_bp, 10_000)`, and net subtracts that fee after per-order discount.
- `overlap_check` validates each vehicle's `discount_bp` in `0..=10_000`, stacks multiplicatively by repeatedly applying `round_div(remaining_bp * (10_000 - d), 10_000)`, converts stacked discount to margin cost as `round_div(stacked_bp * 11, 10)`, and sets `overlap_guard` to `blocked` when post-stack margin is below `margin_floor_bp`, else `clear`. A missing or non-string vehicle `kind` is output as `"vehicle"`. Blocked is an output field, not an error.

## Connections

- `cosmo_host/native/storefront_upsell/src/lib.rs` depends on `serde_json` for parsing and constructing output and on `rustler` for NIF registration.
- `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program` for `AccountInfo`, `entrypoint`, `ProgramResult`, `msg`, `Pubkey`, and `sol_log_data`.

## Review notes

- Check any change to JSON input keys, output keys, or `mechanic` values against consumers, since the provided source shows only the NIF boundary and direct `engine` tests.
- Re-verify rounding, the hardcoded `10/11` and `11/10` GST conversions, and unchecked ranges: several basis-point and count inputs have no individual range validation, and several sums and products are `i64` arithmetic outside `round_div`'s `i128` calculation.
- For `bundle_forecast`, preserve the shared cost basis between bundle and separate contributions and test both refused and non-refused cases; for `overlap_check`, test empty, single, and multiple vehicle arrays.
- For the witness program, confirm any added account or data validation is intentional: the shown code accepts all accounts and instruction data and changes no state.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/storefront_upsell/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
