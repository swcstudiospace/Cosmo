//! The §2 margin engine: the full AU cost stack as pure arithmetic.
//!
//! JSON in, JSON out; all money is integer AUD cents (source-currency
//! amounts are integer cents of that currency); rates are basis
//! points; the FX rate is micro-units (rate × 1,000,000). Every money
//! line is rounded to cents when computed and totals sum the rounded
//! lines — the convention of the RESEARCH worked examples this crate
//! is conformance-tested against (§2.5).
//!
//! UNSOURCED inputs (DESIGN §2.3) are *required* fields of the
//! request: broker fee, port/local delivery, removal and disposal
//! rates have no defaults in this crate, in config, or in fixtures
//! with real values. A missing one is a named error, which the host
//! maps to the candidate node's `gated` question — never a
//! substituted "typical" number.

use serde_json::{json, Map, Value};

use crate::tables;

/// The engine version stamped into every evaluation record.
pub const ENGINE_VERSION: &str = "storefront_margin/0.1.0";

// ------------------------------------------------------------------
// Request extraction — every helper names the missing field.

fn obj<'a>(v: &'a Value, path: &str) -> Result<&'a Map<String, Value>, String> {
    v.as_object()
        .ok_or_else(|| format!("missing required input: {path} (object expected)"))
}

fn field<'a>(o: &'a Map<String, Value>, key: &str, path: &str) -> Result<&'a Value, String> {
    o.get(key)
        .ok_or_else(|| format!("missing required input: {path}.{key}"))
}

fn req_i64(o: &Map<String, Value>, key: &str, path: &str) -> Result<i64, String> {
    field(o, key, path)?
        .as_i64()
        .ok_or_else(|| format!("invalid input: {path}.{key} (integer expected)"))
}

fn req_bool(o: &Map<String, Value>, key: &str, path: &str) -> Result<bool, String> {
    field(o, key, path)?
        .as_bool()
        .ok_or_else(|| format!("invalid input: {path}.{key} (boolean expected)"))
}

fn req_str<'a>(o: &'a Map<String, Value>, key: &str, path: &str) -> Result<&'a str, String> {
    field(o, key, path)?
        .as_str()
        .ok_or_else(|| format!("invalid input: {path}.{key} (string expected)"))
}

fn opt_i64(o: &Map<String, Value>, key: &str, path: &str) -> Result<Option<i64>, String> {
    match o.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => v
            .as_i64()
            .map(Some)
            .ok_or_else(|| format!("invalid input: {path}.{key} (integer expected)")),
    }
}

// ------------------------------------------------------------------
// Landed-cost computation (shipment totals, AUD cents, line-rounded).

struct Landed {
    goods: i64,
    payment_fee: i64,
    agent_fee: i64,
    freight: i64,
    insurance: i64,
    duty: i64,
    import_gst: i64,
    ipc: i64,
    biosecurity: i64,
    qc: i64,
    economic_total: i64,
    cash_total: i64,
}

fn convert(src_cents: i64, rate_micros: i64) -> i64 {
    tables::round_div(src_cents as i128 * rate_micros as i128, 1_000_000)
}

/// Chargeable weight per unit in grams: max(actual, volumetric) for
/// air (÷6,000) and courier (÷5,000) when dims are known (F2);
/// otherwise the actual weight.
fn check_bp(value: i64, path: &str) -> Result<(), String> {
    if (0..=10_000).contains(&value) {
        Ok(())
    } else {
        Err(format!(
            "invalid input: {path} (basis points in 0..=10000 expected)"
        ))
    }
}

fn check_non_negative(value: i64, path: &str) -> Result<(), String> {
    if value >= 0 {
        Ok(())
    } else {
        Err(format!(
            "invalid input: {path} (non-negative integer expected)"
        ))
    }
}

/// The money-input ranges for one evaluation (DESIGN §2.1 inputs
/// are money and rates; negative prices/fees and impossible
/// rates are invalid input, not arithmetic).
fn validate_ranges(req: &Map<String, Value>, rate_micros: i64, rail_bp: i64) -> Result<(), String> {
    if rate_micros <= 0 {
        return Err("invalid input: fx.rate_micros (positive integer expected)".into());
    }
    check_bp(rail_bp, "fx.rail_bp")?;

    let goods = obj(field(req, "goods", "request")?, "goods")?;
    let goods_price = req_i64(goods, "price_cents", "goods")?;
    if goods_price <= 0 {
        return Err("invalid input: goods.price_cents (positive integer expected)".into());
    }
    check_bp(
        req_i64(req, "payment_fee_bp", "request")?,
        "request.payment_fee_bp",
    )?;
    check_bp(
        req_i64(req, "agent_commission_bp", "request")?,
        "request.agent_commission_bp",
    )?;
    check_bp(
        req_i64(req, "insurance_bp", "request")?,
        "request.insurance_bp",
    )?;
    check_non_negative(
        req_i64(req, "qc_total_cents", "request")?,
        "request.qc_total_cents",
    )?;

    let duty = obj(field(req, "duty", "request")?, "duty")?;
    check_bp(req_i64(duty, "rate_bp", "duty")?, "duty.rate_bp")?;
    check_bp(
        req_i64(duty, "anti_dumping_bp", "duty")?,
        "duty.anti_dumping_bp",
    )?;

    let border = obj(field(req, "border", "request")?, "border")?;
    check_non_negative(
        req_i64(border, "broker_cents", "border")?,
        "border.broker_cents",
    )?;
    check_non_negative(
        req_i64(border, "port_local_cents", "border")?,
        "border.port_local_cents",
    )?;

    let fq = obj(field(req, "freight_quote", "request")?, "freight_quote")?;
    check_non_negative(
        req_i64(fq, "amount_cents", "freight_quote")?,
        "freight_quote.amount_cents",
    )?;

    if let Some(Value::Object(sell)) = req.get("sell") {
        check_non_negative(
            req_i64(sell, "prep_cents_per_unit", "sell")?,
            "sell.prep_cents_per_unit",
        )?;
        check_non_negative(
            req_i64(sell, "removal_cents_per_unit", "sell")?,
            "sell.removal_cents_per_unit",
        )?;
        check_non_negative(
            req_i64(sell, "disposal_cents_per_unit", "sell")?,
            "sell.disposal_cents_per_unit",
        )?;
        check_bp(
            req_i64(sell, "returns_allowance_bp", "sell")?,
            "sell.returns_allowance_bp",
        )?;
        if let Some(Value::Object(compliance)) = sell.get("compliance") {
            // The compliance cost is optional in the input (an
            // unchecked state carries none); when present it is
            // range-checked like every other money input.
            if let Some(cost) = opt_i64(compliance, "cost_cents_per_unit", "sell.compliance")? {
                check_non_negative(cost, "sell.compliance.cost_cents_per_unit")?;
            }
        }
    }
    Ok(())
}

/// The dims product, validated: every entry must be an integer.
/// Silently dropping a non-integer entry (a string, a float)
/// would understate the volumetric weight and the freight charge
/// — malformed dims are an invalid-input error, not a smaller box.
fn dims_product(dims: &[Value]) -> Result<i64, String> {
    let mut product: i64 = 1;
    for d in dims {
        match d.as_i64() {
            Some(v) if v > 0 => product *= v,
            _ => {
                return Err(
                    "invalid input: request.dims_cm (array of 3 positive integers expected)"
                        .to_string(),
                )
            }
        }
    }
    Ok(product)
}

fn chargeable_grams(req: &Map<String, Value>, mode: &str) -> Result<i64, String> {
    let actual = req_i64(req, "weight_grams_per_unit", "request")?;
    if actual <= 0 {
        // A zero or negative chargeable weight would divide by
        // zero in the per-kg figures — a named refusal, not a
        // NIF panic.
        return Err(
            "invalid input: request.weight_grams_per_unit (positive integer expected)".to_string(),
        );
    }
    let volumetric = match req.get("dims_cm") {
        Some(Value::Array(dims)) if dims.len() == 3 => {
            let vol = dims_product(dims)?;
            match mode {
                "air" => Some(vol / 6),
                "courier" => Some(vol / 5),
                _ => None,
            }
        }
        // Present but malformed (not exactly 3 entries) is an
        // error, not a silent fall back to actual weight.
        Some(_) => {
            return Err(
                "invalid input: request.dims_cm (array of 3 positive integers expected)"
                    .to_string(),
            )
        }
        None => None,
    };
    Ok(match volumetric {
        Some(v) => actual.max(v),
        None => actual,
    })
}

fn freight_source_total(
    fq: &Map<String, Value>,
    units: i64,
    chargeable_g: i64,
) -> Result<i64, String> {
    let amount = req_i64(fq, "amount_cents", "freight_quote")?;
    let basis = req_str(fq, "basis", "freight_quote")?;
    // A freight figure without provenance is not a quote (F1).
    req_str(fq, "source", "freight_quote")?;
    req_str(fq, "quoted_at", "freight_quote")?;
    match basis {
        "per_kg" => Ok(tables::round_div(
            amount as i128 * (units as i128 * chargeable_g as i128),
            1_000,
        )),
        "per_cbm" => {
            let cbm_milli = req_i64(fq, "cbm_milli_per_unit", "freight_quote")?;
            Ok(tables::round_div(
                amount as i128 * units as i128 * cbm_milli as i128,
                1_000,
            ))
        }
        "per_unit" => Ok(amount * units),
        "per_shipment" => Ok(amount),
        other => Err(format!(
            "invalid input: freight_quote.basis {other:?} (per_kg|per_cbm|per_unit|per_shipment expected)"
        )),
    }
}

fn landed(
    req: &Map<String, Value>,
    rate_micros: i64,
    rail_bp: i64,
    prep_per_unit: i64,
) -> Result<Landed, String> {
    let units = req_i64(req, "units", "request")?;
    if units <= 0 {
        return Err("invalid input: request.units (positive integer expected)".into());
    }
    let goods_o = obj(field(req, "goods", "request")?, "goods")?;
    let goods_price = req_i64(goods_o, "price_cents", "goods")?;
    let payment_bp = req_i64(req, "payment_fee_bp", "request")?;
    let agent_bp = req_i64(req, "agent_commission_bp", "request")?;
    let qc_src = req_i64(req, "qc_total_cents", "request")?;
    let fq = obj(field(req, "freight_quote", "request")?, "freight_quote")?;
    let mode = req_str(fq, "mode", "freight_quote")?;
    let insurance_bp = req_i64(req, "insurance_bp", "request")?;
    let duty_o = obj(field(req, "duty", "request")?, "duty")?;
    let duty_bp = req_i64(duty_o, "rate_bp", "duty")?;
    let coo = req_bool(duty_o, "coo_in_hand", "duty")?;
    let anti_dumping_bp = req_i64(duty_o, "anti_dumping_bp", "duty")?;
    let border = obj(field(req, "border", "request")?, "border")?;
    // UNSOURCED (DESIGN §2.3/F8): required, no defaults — the error
    // names the exact missing line.
    let broker = req_i64(border, "broker_cents", "border")?;
    let port_local = req_i64(border, "port_local_cents", "border")?;
    let gst_registered = req_bool(req, "gst_registered", "request")?;

    let chargeable_g = chargeable_grams(req, mode)?;
    let freight_src = freight_source_total(fq, units, chargeable_g)?;

    // B1+B2: goods at the rail-adjusted rate; every other converted
    // line converts at the quoted rate (the rail is the cost of
    // converting to pay for goods, RESEARCH §2.4).
    let goods = tables::round_div(
        goods_price as i128 * units as i128 * rate_micros as i128 * (10_000 - rail_bp) as i128,
        10_000_000_000i128,
    );
    let payment_fee = tables::round_div(goods as i128 * payment_bp as i128, 10_000);
    let agent_fee = tables::round_div(goods as i128 * agent_bp as i128, 10_000);
    let freight = convert(freight_src, rate_micros);
    let qc = convert(qc_src, rate_micros);
    // F3: insurance on 110% of (goods + freight).
    let insurance = tables::round_div(
        (goods as i128 + freight as i128) * 11 * insurance_bp as i128,
        100_000,
    );
    // F4/F5: duty on the customs value (goods only); a certificate of
    // origin in hand zeroes the ordinary rate — anti-dumping survives.
    let cv = goods;
    let below_threshold = cv <= 100_000;
    let effective_duty_bp = if coo {
        anti_dumping_bp
    } else {
        duty_bp + anti_dumping_bp
    };
    let duty = if below_threshold {
        0
    } else {
        tables::round_div(cv as i128 * effective_duty_bp as i128, 10_000)
    };
    // F6: VoTI = CV + duty + freight + insurance; GST 10% of VoTI.
    let voti = cv + duty + freight + insurance;
    let import_gst = if below_threshold {
        0
    } else {
        tables::round_div(voti as i128, 10)
    };
    let ipc = tables::ipc_cents(cv);
    let biosecurity = tables::biosecurity_cents(mode, cv);
    let prep_total = prep_per_unit * units;

    let mut economic = goods
        + payment_fee
        + agent_fee
        + freight
        + insurance
        + duty
        + ipc
        + biosecurity
        + qc
        + broker
        + port_local
        + prep_total;
    // §2.2 FBA-AU trap: an unregistered seller's import GST is a real
    // cost, so it sits in the economic column, not the cash column.
    if !gst_registered {
        economic += import_gst;
    }
    let cash = if gst_registered {
        economic + import_gst
    } else {
        economic
    };

    Ok(Landed {
        goods,
        payment_fee,
        agent_fee,
        freight,
        insurance,
        duty,
        import_gst,
        ipc,
        biosecurity,
        qc,
        economic_total: economic,
        cash_total: cash,
    })
}

// ------------------------------------------------------------------
// Sell side + verdict.

struct SellOut {
    revenue_ex_gst: i64,
    referral: i64,
    referral_source: String,
    fba: i64,
    fba_source: String,
    storage: i64,
    plan_per_unit: i64,
    plan_note: Option<String>,
    returns: i64,
    compliance_cost: i64,
    compliance_state: String,
    removal: i64,
    disposal: i64,
    aged_warning_monthly: Option<i64>,
    deductions: i64,
}

fn sell_side(sell: &Map<String, Value>, req: &Map<String, Value>) -> Result<SellOut, String> {
    let price = req_i64(sell, "price_cents", "sell")?;
    if price <= 0 {
        return Err("invalid input: sell.price_cents (positive integer expected)".into());
    }
    let delivery = opt_i64(sell, "delivery_cents", "sell")?.unwrap_or(0);
    let revenue_ex_gst = tables::round_div(price as i128 * 10, 11);

    // Fees: an SP-API Product Fees estimate (passed in as an
    // override, labelled) supersedes the versioned table (S2).
    let (referral, referral_source) = match sell.get("fees_override") {
        Some(Value::Object(o)) => (
            req_i64(o, "referral_cents", "sell.fees_override")?,
            "spapi_estimate".to_string(),
        ),
        _ => {
            let category = req_str(sell, "category", "sell")?;
            match tables::referral_fee_cents(category, price + delivery) {
                Some(fee) => (fee, "fee_table".to_string()),
                None => {
                    return Err(format!(
                        "no referral rate for category {category:?} in fee table {} — use an SP-API fees estimate",
                        tables::FEE_TABLE_VERSION
                    ))
                }
            }
        }
    };

    let fba_o = obj(field(sell, "fba", "sell")?, "sell.fba")?;
    let (fba, fba_source) = match sell.get("fees_override") {
        Some(Value::Object(o)) => (
            req_i64(o, "fba_cents", "sell.fees_override")?,
            "spapi_estimate".to_string(),
        ),
        _ => {
            let tier = req_str(fba_o, "size_tier", "sell.fba")?;
            let actual_g = req_i64(req, "weight_grams_per_unit", "request")?;
            // Parcels ship at the greater of unit and dimensional
            // weight (L×W×H ÷ 4,000) [S3].
            let shipping_g =
                match req.get("dims_cm") {
                    Some(Value::Array(dims)) if dims.len() == 3 && tier == "parcel" => {
                        let vol = dims_product(dims)?;
                        actual_g.max(vol * 1_000 / 4_000)
                    }
                    Some(Value::Array(dims)) if dims.len() == 3 => actual_g,
                    Some(_) => return Err(
                        "invalid input: request.dims_cm (array of 3 positive integers expected)"
                            .to_string(),
                    ),
                    None => actual_g,
                };
            match tables::fba_fee_cents(tier, shipping_g, price) {
                Some(fee) => (fee, "fee_table".to_string()),
                None => {
                    return Err(format!(
                        "no FBA table row for tier {tier:?} at {shipping_g} g / price {price} in fee table {} — use an SP-API fees estimate or extend the table by a reviewed data change",
                        tables::FEE_TABLE_VERSION
                    ))
                }
            }
        }
    };

    let storage_o = obj(field(sell, "storage", "sell")?, "sell.storage")?;
    let volume_micros = req_i64(storage_o, "volume_m3_micros_per_unit", "sell.storage")?;
    let months = req_i64(storage_o, "months", "sell.storage")?;
    let season = req_str(storage_o, "season", "sell.storage")?;
    let oversize = req_bool(storage_o, "oversize", "sell.storage")?;
    let storage_rate = tables::storage_rate_cents_per_m3(season, oversize)
        .ok_or_else(|| format!("invalid input: sell.storage.season {season:?}"))?;
    let storage = tables::round_div(
        volume_micros as i128 * storage_rate as i128 * months as i128,
        1_000_000,
    );
    // S5: aged-inventory exposure is a warning figure, never folded in.
    let aged_warning_monthly = if months * 30 > 270 {
        Some(tables::round_div(
            volume_micros as i128 * tables::AGED_SURCHARGE_CENTS_PER_M3 as i128,
            1_000_000,
        ))
    } else {
        None
    };

    let (plan_per_unit, plan_note) = match sell.get("plan") {
        Some(Value::Object(o)) => {
            let monthly = req_i64(o, "monthly_cents", "sell.plan")?;
            match opt_i64(o, "monthly_unit_volume", "sell.plan")? {
                Some(volume) if volume > 0 => {
                    (tables::round_div(monthly as i128, volume as i128), None)
                }
                _ => (0, Some("excluded_no_divisor".to_string())),
            }
        }
        _ => (0, Some("excluded_no_divisor".to_string())),
    };

    let returns_bp = req_i64(sell, "returns_allowance_bp", "sell")?;
    let returns = tables::round_div(revenue_ex_gst as i128 * returns_bp as i128, 10_000);

    let compliance_o = obj(field(sell, "compliance", "sell")?, "sell.compliance")?;
    let compliance_state = req_str(compliance_o, "state", "sell.compliance")?.to_string();
    let compliance_cost = if compliance_state == "checked" {
        req_i64(compliance_o, "cost_cents_per_unit", "sell.compliance")?
    } else if compliance_state == "not_yet_checked" {
        0
    } else {
        return Err(format!(
            "invalid input: sell.compliance.state {compliance_state:?} (checked|not_yet_checked expected)"
        ));
    };

    // UNSOURCED (S8): removal/disposal are required per-unit inputs.
    let removal = req_i64(sell, "removal_cents_per_unit", "sell")?;
    let disposal = req_i64(sell, "disposal_cents_per_unit", "sell")?;

    let deductions =
        referral + fba + storage + plan_per_unit + returns + compliance_cost + removal + disposal;
    Ok(SellOut {
        revenue_ex_gst,
        referral,
        referral_source,
        fba,
        fba_source,
        storage,
        plan_per_unit,
        plan_note,
        returns,
        compliance_cost,
        compliance_state,
        removal,
        disposal,
        aged_warning_monthly,
        deductions,
    })
}

/// A paper-mode fees estimate from the versioned tables alone:
/// referral + FBA for a category/price/weight/tier, labelled with
/// the table version so callers never mistake it for an SP-API
/// estimate (DESIGN §4.2 `store_fees_estimate`).
pub fn fees_estimate(request_json: &str) -> Result<String, String> {
    let parsed: Value = serde_json::from_str(request_json)
        .map_err(|e| format!("request is not valid JSON: {e}"))?;
    let req = obj(&parsed, "fees")?;
    let category = req_str(req, "category", "fees")?;
    let price = req_i64(req, "price_cents", "fees")?;
    let delivery = opt_i64(req, "delivery_cents", "fees")?.unwrap_or(0);
    let tier = req_str(req, "size_tier", "fees")?;
    let weight = req_i64(req, "weight_grams", "fees")?;

    let referral = tables::referral_fee_cents(category, price + delivery).ok_or_else(|| {
        format!(
            "no referral rate for category {category:?} in fee table {}",
            tables::FEE_TABLE_VERSION
        )
    })?;
    let fba = tables::fba_fee_cents(tier, weight, price).ok_or_else(|| {
        format!(
            "no FBA table row for tier {tier:?} at {weight} g / price {price} in fee table {}",
            tables::FEE_TABLE_VERSION
        )
    })?;

    Ok(json!({
        "source": "fee_table",
        "fee_table_version": tables::FEE_TABLE_VERSION,
        "referral_cents": referral,
        "fba_cents": fba,
        "total_fees_cents": referral + fba
    })
    .to_string())
}

/// Evaluate one request JSON document. Returns the evaluation JSON
/// or a named-input error.
pub fn evaluate(request_json: &str) -> Result<String, String> {
    let parsed: Value = serde_json::from_str(request_json)
        .map_err(|e| format!("request is not valid JSON: {e}"))?;
    let req = obj(&parsed, "request")?;

    let units = req_i64(req, "units", "request")?;
    if units <= 0 {
        return Err("invalid input: request.units (positive integer expected)".into());
    }
    let fx_o = obj(field(req, "fx", "request")?, "fx")?;
    let rate_micros = req_i64(fx_o, "rate_micros", "fx")?;
    let rail_bp = req_i64(fx_o, "rail_bp", "fx")?;
    // Range discipline: an FX rate of zero (or negative) and
    // out-of-range basis points silently corrupt every downstream
    // figure. All money inputs are validated by name here, before
    // any arithmetic.
    validate_ranges(req, rate_micros, rail_bp)?;
    let provenance_sufficient = req_bool(req, "provenance_sufficient", "request")?;
    let mandatory_class = req_bool(req, "mandatory_standard_class", "request")?;
    let gst_registered = req_bool(req, "gst_registered", "request")?;
    let th = obj(field(req, "thresholds", "request")?, "thresholds")?;
    let min_net = req_i64(th, "min_net_cents", "thresholds")?;
    let min_per_kg = req_i64(th, "min_per_kg_cents", "thresholds")?;
    let margin_floor_bp = req_i64(th, "margin_floor_bp", "thresholds")?;
    let shape_price = req_i64(th, "shape_price_cents", "thresholds")?;
    let shape_gap_bp = req_i64(th, "shape_gap_bp", "thresholds")?;
    let stress_bp = req_i64(th, "stress_bp", "thresholds")?;
    let freight_near_zero = req_i64(th, "freight_near_zero_cents", "thresholds")?;

    let sell = match req.get("sell") {
        Some(Value::Object(o)) => Some(o),
        _ => None,
    };
    let prep_per_unit = match &sell {
        Some(s) => req_i64(s, "prep_cents_per_unit", "sell")?,
        None => opt_i64(req, "prep_cents_per_unit", "request")?.unwrap_or(0),
    };

    let l = landed(req, rate_micros, rail_bp, prep_per_unit)?;
    let per_unit = |total: i64| tables::round_div(total as i128, units as i128);
    let economic_unit = per_unit(l.economic_total);
    let cash_unit = per_unit(l.cash_total);
    let gst_unit = per_unit(l.import_gst);
    let freight_unit = per_unit(l.freight);

    let fq = obj(field(req, "freight_quote", "request")?, "freight_quote")?;
    let mode = req_str(fq, "mode", "freight_quote")?;
    let chargeable_g = chargeable_grams(req, mode)?;

    let mut warnings: Vec<Value> = vec![];
    if l.goods <= 100_000 {
        warnings.push(json!({"code": "below_a1000_threshold", "detail": "customs value at or under A$1,000: no duty/GST/IPC/biosecurity at the border (SAC regime)"}));
    }
    if !gst_registered {
        warnings.push(json!({"code": "gst_unregistered_import_gst_in_cost", "detail": "seller not GST-registered: import GST is carried in the economic landed cost (DESIGN §2.2)"}));
    }
    if req_bool(req, "double_gst_risk", "request").unwrap_or(false) {
        warnings.push(json!({"code": "double_gst_risk", "detail": "US-lane consumer purchase may bake LVIG GST in at checkout with no credit on bulk import (DESIGN §2.2)"}));
    }

    let base = json!({
        "engine_version": ENGINE_VERSION,
        "fee_table_version": tables::FEE_TABLE_VERSION,
        "fee_table_source": tables::FEE_TABLE_SOURCE,
        "lines": {
            "goods_aud_total": l.goods,
            "payment_fee_total": l.payment_fee,
            "agent_fee_total": l.agent_fee,
            "freight_aud_total": l.freight,
            "insurance_total": l.insurance,
            "duty_total": l.duty,
            "import_gst_total": l.import_gst,
            "ipc_total": l.ipc,
            "biosecurity_total": l.biosecurity,
            "qc_aud_total": l.qc,
            "landed_cash_total": l.cash_total,
            "landed_economic_total": l.economic_total
        },
        "cash_landed_cents_per_unit": cash_unit,
        "economic_landed_cents_per_unit": economic_unit,
        "import_gst_cents_per_unit": gst_unit,
        "freight_cents_per_unit": freight_unit,
        "chargeable_grams_per_unit": chargeable_g
    });

    let Some(sell) = sell else {
        let mut out = base;
        out["warnings"] = json!(warnings);
        out["verdict"] = json!("landed_only");
        out["kill_rule"] = Value::Null;
        out["rules_fired"] = json!([]);
        return Ok(out.to_string());
    };

    let s = sell_side(sell, req)?;
    if let Some(monthly) = s.aged_warning_monthly {
        warnings.push(json!({"code": "aged_surcharge_exposure", "monthly_cents_per_unit": monthly, "detail": "expected stock age passes 271 days: aged-inventory surcharge exposure at the 271-300 day band (DESIGN §2.1 S5)"}));
    }

    let net = s.revenue_ex_gst - economic_unit - s.deductions;
    let margin_bp = tables::round_div(net as i128 * 10_000, s.revenue_ex_gst as i128);
    let margin_per_kg = tables::round_div(net as i128 * 1_000, chargeable_g as i128);
    let roi_bp = if economic_unit > 0 {
        tables::round_div(net as i128 * 10_000, economic_unit as i128)
    } else {
        0
    };

    // FX stress (rule 6): recompute the landed side at ±stress_bp on
    // the FX rate and take the worse net.
    let stressed_net = {
        let mut worst: Option<i64> = None;
        for sign in [1i64, -1] {
            let stressed_rate = tables::round_div(
                rate_micros as i128 * (10_000 + sign * stress_bp) as i128,
                10_000,
            );
            let sl = landed(req, stressed_rate, rail_bp, prep_per_unit)?;
            let s_net = s.revenue_ex_gst - per_unit(sl.economic_total) - s.deductions;
            worst = Some(match worst {
                None => s_net,
                Some(w) => w.min(s_net),
            });
        }
        worst.unwrap_or(net)
    };
    let stressed_margin_bp =
        tables::round_div(stressed_net as i128 * 10_000, s.revenue_ex_gst as i128);
    let stressed_per_kg = tables::round_div(stressed_net as i128 * 1_000, chargeable_g as i128);

    // Kill-rules, evaluated in DESIGN §2.4 order; the first firing
    // rule is the recorded verdict reason.
    let mut fired: Vec<i64> = vec![];
    if !provenance_sufficient {
        fired.push(1);
    }
    if net < min_net {
        fired.push(2);
    }
    if margin_per_kg < min_per_kg {
        fired.push(3);
    }
    if margin_bp < margin_floor_bp {
        fired.push(4);
    }
    // Rule 5 (break-even shape): sub-A$60 price within the gap of a
    // known AU lowest price, without near-zero freight.
    let price = req_i64(sell, "price_cents", "sell")?;
    if price < shape_price && freight_unit > freight_near_zero {
        if let Some(lowest) = opt_i64(sell, "au_lowest_price_cents", "sell")? {
            let ceiling =
                tables::round_div(lowest as i128 * (10_000 + shape_gap_bp) as i128, 10_000);
            if price <= ceiling {
                fired.push(5);
            }
        }
    }
    // Rule 6 fires only when the unstressed evaluation passed
    // rules 2–4 but the stressed one fails any of them.
    let unstressed_core_pass = !(fired.contains(&2) || fired.contains(&3) || fired.contains(&4));
    let stressed_core_fail = stressed_net < min_net
        || stressed_per_kg < min_per_kg
        || stressed_margin_bp < margin_floor_bp;
    if unstressed_core_pass && stressed_core_fail {
        fired.push(6);
    }

    let rule7_gated = s.compliance_state == "not_yet_checked" && mandatory_class;
    let (verdict, kill_rule, gate_reason) = if let Some(first) = fired.first() {
        ("kill", Some(*first), None)
    } else if rule7_gated {
        (
            "gated",
            None,
            Some("compliance cost not yet checked for a mandatory-standard class (DESIGN §2.4 rule 7)"),
        )
    } else {
        ("pass", None, None)
    };

    let mut out = base;
    out["warnings"] = json!(warnings);
    out["verdict"] = json!(verdict);
    out["kill_rule"] = json!(kill_rule);
    out["rules_fired"] = json!(fired);
    out["gate_reason"] = json!(gate_reason);
    out["sell"] = json!({
        "revenue_ex_gst_cents": s.revenue_ex_gst,
        "referral_cents": s.referral,
        "referral_source": s.referral_source,
        "fba_cents": s.fba,
        "fba_source": s.fba_source,
        "storage_cents": s.storage,
        "plan_cents_per_unit": s.plan_per_unit,
        "plan_note": s.plan_note,
        "returns_cents": s.returns,
        "compliance_cost_cents": s.compliance_cost,
        "removal_cents": s.removal,
        "disposal_cents": s.disposal
    });
    out["net_cents_per_unit"] = json!(net);
    out["margin_bp"] = json!(margin_bp);
    out["margin_per_kg_cents"] = json!(margin_per_kg);
    out["roi_bp"] = json!(roi_bp);
    out["stressed_net_cents_per_unit"] = json!(stressed_net);
    Ok(out.to_string())
}
