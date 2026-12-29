//! `storefront_margin` — the Storefront margin engine (DESIGN §2).
//!
//! Pure, deterministic arithmetic over a JSON request: the full AU
//! cost stack (buy side, border/freight side, Amazon AU sell side),
//! the versioned referral/FBA/storage tables, the seven kill-rules
//! and the ±5% FX stress test. No I/O, no persistence, no clock —
//! the same request always produces the same evaluation, which is
//! what makes the RESEARCH worked examples usable as conformance
//! fixtures (§2.5).
//!
//! The NIF boundary is JSON strings both ways so the crate stays
//! host-agnostic and cargo-testable without the BEAM; the Elixir
//! wrapper (`CosmoHost.Storefront.Native.Margin`) owns decoding.

mod engine;
mod tables;

#[cfg(test)]
mod tests;

/// Evaluate one margin request JSON document. Always returns a JSON
/// string: the evaluation, or `{"error": "..."}` naming the exact
/// missing/invalid input (UNSOURCED inputs have no defaults — a
/// missing one is this error, never a substituted number).
#[rustler::nif]
fn evaluate(request_json: String) -> String {
    match engine::evaluate(&request_json) {
        Ok(out) => out,
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    }
}

/// A paper-mode fees estimate from the versioned tables (JSON in/out).
#[rustler::nif]
fn fees_estimate(request_json: String) -> String {
    match engine::fees_estimate(&request_json) {
        Ok(out) => out,
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    }
}

/// The versioned fee tables as JSON, for the paper-mode fees
/// estimate tool and for evaluation transparency.
#[rustler::nif]
fn fee_tables() -> String {
    serde_json::json!({
        "fee_table_version": tables::FEE_TABLE_VERSION,
        "source": tables::FEE_TABLE_SOURCE,
        "referral": {
            "consumer_electronics": "8%",
            "electronics_accessories": "13.5%",
            "home_and_kitchen": "13%",
            "toys_and_games": "12%",
            "beauty_health": "8% up to A$20, 13% above",
            "baby": "8% up to A$20, 11% above",
            "grocery": "8% up to A$20, 10% above",
            "clothing": "10% up to A$20, 13% above",
            "computers": "8% on the portion up to A$150, 6% above",
            "jewellery": "15% on the portion up to A$200, 5% above",
            "media": "15% + A$1.00 closing fee",
            "everything_else": "15%"
        },
        "fba_rows": [
            {"tier": "small_envelope", "weight": "<=75g", "price_band": "<A$13", "fee_cents": 364},
            {"tier": "small_envelope", "weight": "<=75g", "price_band": ">=A$13", "fee_cents": 455},
            {"tier": "standard_envelope", "weight": "76-225g", "price_band": ">=A$13", "fee_cents": 526},
            {"tier": "large_envelope", "weight": "<=225g", "price_band": ">=A$13", "fee_cents": 678},
            {"tier": "standard_parcel", "weight": "<=250g", "price_band": "any", "fee_cents": 734},
            {"tier": "parcel", "weight": "501-1000g", "price_band": ">=A$13", "fee_cents": 922}
        ],
        "storage_cents_per_m3_month": {
            "jan_sep": {"standard": 3700, "oversize": 3420},
            "oct_dec": {"standard": 5180, "oversize": 4800}
        },
        "border": {
            "ipc": "A$50 for customs value A$1,001-9,999; A$152 for >=A$10,000; nil at or under A$1,000",
            "biosecurity": "A$48 air / A$71 sea on full declarations"
        }
    })
    .to_string()
}

rustler::init!(
    "Elixir.CosmoHost.Storefront.Native.Margin",
    [evaluate, fees_estimate, fee_tables]
);
