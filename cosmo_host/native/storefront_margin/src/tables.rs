//! Versioned AU fee tables for the margin engine (DESIGN §2.1 S2/S3/S4,
//! F7). Every figure here is carried from the programme's RESEARCH.md
//! (W1) with its source class labelled; the tables are data in the
//! crate, versioned, and change only by a reviewed data change — never
//! scattered constants in the arithmetic.
//!
//! Sources: referral percentages and FBA anchors are Amazon AU's
//! published pricing page as captured in RESEARCH §2.2/§5.3
//! [S1][S3][S4] (secondary-sourced: the in-account schedule is the
//! authority, verified at W4 per DESIGN §11 W4.2). Border charges are
//! ABF figures from RESEARCH §1.5 [L2][L3].

/// The fee-table version stamped into every evaluation record.
pub const FEE_TABLE_VERSION: &str = "au-fees-2026-12-29.1";

/// Provenance note carried with the tables (never a value).
pub const FEE_TABLE_SOURCE: &str = "Amazon AU pricing page + ABF charges as captured in RESEARCH.md (W1) [S1][S3][S4][L2][L3]; secondary-sourced, verify in Seller Central (DESIGN W4.2)";

/// Referral fee in AUD cents for a category at a total sales price
/// (incl. delivery/gift wrap, DESIGN §2.1 S2). `None` for an unknown
/// category — the engine errors rather than guessing a rate.
pub fn referral_fee_cents(category: &str, total_price_cents: i64) -> Option<i64> {
    let bp = |rate_bp: i64, base: i64| round_div((base * rate_bp) as i128, 10_000);
    let banded = |threshold: i64, low_bp: i64, high_bp: i64| {
        if total_price_cents <= threshold {
            bp(low_bp, total_price_cents)
        } else {
            bp(high_bp, total_price_cents)
        }
    };
    // Portioned: the low rate applies to the portion up to the
    // threshold, the high rate to the portion above (Computers,
    // Jewellery per RESEARCH §5.3 table).
    let portioned = |threshold: i64, low_bp: i64, high_bp: i64| {
        let low_part = total_price_cents.min(threshold);
        let high_part = (total_price_cents - threshold).max(0);
        round_div((low_part * low_bp + high_part * high_bp) as i128, 10_000)
    };
    match category {
        "consumer_electronics" => Some(bp(800, total_price_cents)),
        "electronics_accessories" => Some(bp(1350, total_price_cents)),
        "home_and_kitchen" => Some(bp(1300, total_price_cents)),
        "toys_and_games" => Some(bp(1200, total_price_cents)),
        "beauty_health" => Some(banded(2_000, 800, 1_300)),
        "baby" => Some(banded(2_000, 800, 1_100)),
        "grocery" => Some(banded(2_000, 800, 1_000)),
        "clothing" => Some(banded(2_000, 1_000, 1_300)),
        "computers" => Some(portioned(15_000, 800, 600)),
        "jewellery" => Some(portioned(20_000, 1_500, 500)),
        // Media: 15% plus the A$1.00/item closing fee [S2].
        "media" => Some(bp(1_500, total_price_cents) + 100),
        "everything_else" => Some(bp(1_500, total_price_cents)),
        _ => None,
    }
}

/// FBA fulfilment fee in AUD cents from the sourced anchor rows of the
/// AU size/weight/price-band matrix (DESIGN §2.1 S3). The matrix is
/// deliberately partial: only rows RESEARCH actually captured exist.
/// `None` means "no sourced row" — the engine errors and the caller
/// uses an SP-API Product Fees estimate instead of an invented fee.
pub fn fba_fee_cents(size_tier: &str, shipping_weight_grams: i64, price_cents: i64) -> Option<i64> {
    let ge13 = price_cents >= 1_300;
    match (size_tier, shipping_weight_grams, ge13) {
        // Small envelope ≤75 g: A$3.64 (<A$13) / A$4.55 (≥A$13) [S1][S3].
        ("small_envelope", w, false) if w <= 75 => Some(364),
        ("small_envelope", w, true) if w <= 75 => Some(455),
        // Standard envelope 76–225 g: A$5.26 (≥A$13 column) [S1].
        ("standard_envelope", w, true) if (76..=225).contains(&w) => Some(526),
        // Large envelope ≤225 g: A$6.78 [S1 table row].
        ("large_envelope", w, true) if w <= 225 => Some(678),
        // Standard parcel ≤250 g: A$7.34 [S4] (Example B's row).
        ("standard_parcel", w, _) if w <= 250 => Some(734),
        // Parcel 501–1,000 g: A$9.22 (≥A$13) [S3] (Example A's row).
        ("parcel", w, true) if (501..=1_000).contains(&w) => Some(922),
        _ => None,
    }
}

/// FBA storage rate, AUD cents per m³ per month (DESIGN §2.1 S4).
pub fn storage_rate_cents_per_m3(season: &str, oversize: bool) -> Option<i64> {
    match (season, oversize) {
        ("jan_sep", false) => Some(3_700),
        ("oct_dec", false) => Some(5_180),
        ("jan_sep", true) => Some(3_420),
        ("oct_dec", true) => Some(4_800),
        _ => None,
    }
}

/// Aged-inventory surcharge rate at the 271–300 day band, AUD cents
/// per m³ per month [S4] — surfaced as a warning figure only
/// (DESIGN §2.1 S5), never folded into the net.
pub const AGED_SURCHARGE_CENTS_PER_M3: i64 = 15_500;

/// Import Processing Charge (electronic N10) in AUD cents for a
/// shipment customs value (DESIGN §2.1 F7): A$50 for
/// A$1,001–9,999, A$152 for ≥A$10,000, none at or below the
/// A$1,000 low-value threshold.
pub fn ipc_cents(customs_value_total_cents: i64) -> i64 {
    if customs_value_total_cents <= 100_000 {
        0
    } else if customs_value_total_cents < 1_000_000 {
        5_000
    } else {
        15_200
    }
}

/// Biosecurity charge in AUD cents by arrival mode [L2][L3]:
/// A$48 air / A$71 sea on full import declarations; nothing at or
/// below the A$1,000 threshold.
pub fn biosecurity_cents(mode: &str, customs_value_total_cents: i64) -> i64 {
    if customs_value_total_cents <= 100_000 {
        0
    } else if mode == "sea_lcl" || mode == "sea_fcl" {
        7_100
    } else {
        4_800
    }
}

/// Round `numer / denom` to the nearest integer, halves away from
/// zero — the worked examples' own line-rounding convention
/// (RESEARCH §1.5/§2.7: every money line is rounded to cents when
/// computed and totals sum the rounded lines).
pub fn round_div(numer: i128, denom: i128) -> i64 {
    debug_assert!(denom > 0);
    let q = numer / denom;
    let r = numer % denom;
    let rounded = if 2 * r.abs() >= denom {
        q + if numer < 0 { -1 } else { 1 }
    } else {
        q
    };
    rounded as i64
}
