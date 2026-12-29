//! `storefront_upsell` — the §10 planner maths: per-mechanic net
//! contribution forecasts (Subscribe & Save, A+ cross-sell, virtual
//! bundles, variations, coupons), the bundle cannibalisation split,
//! and the promotion-overlap stacking computation.
//!
//! The planner plans; it never applies anything. Amazon's marketing
//! ceilings ("up to 8%/20%") appear nowhere in this crate: the A+
//! lift input is validated against the evidenced 3–10% agency range
//! and rejected above it. The S&S forecast cannot be computed
//! without a seller-set retention curve — Amazon publishes no
//! lifetime/churn figure, so the curve is an explicit assumption in
//! every plan record, never an imported vendor percentage.

use serde_json::{json, Value};

mod engine {
    use serde_json::{json, Value};

    pub fn round_div(numer: i128, denom: i128) -> i64 {
        let q = numer / denom;
        let r = numer % denom;
        let rounded = if 2 * r.abs() >= denom {
            q + if numer < 0 { -1 } else { 1 }
        } else {
            q
        };
        rounded as i64
    }

    fn parse(s: &str) -> Result<Value, String> {
        serde_json::from_str(s).map_err(|e| format!("request is not valid JSON: {e}"))
    }

    fn gi(v: &Value, key: &str, path: &str) -> Result<i64, String> {
        v.get(key)
            .and_then(|x| x.as_i64())
            .ok_or_else(|| format!("missing required input: {path}.{key} (integer expected)"))
    }

    /// Per-order contribution for one ASIN from its evaluation
    /// figures (all AUD cents): ex-GST revenue minus landed,
    /// referral, FBA and the other per-unit deductions the margin
    /// engine already itemised.
    fn contribution(econ: &Value, path: &str) -> Result<i64, String> {
        Ok(gi(econ, "revenue_ex_gst_cents", path)?
            - gi(econ, "economic_landed_cents", path)?
            - gi(econ, "referral_cents", path)?
            - gi(econ, "fba_cents", path)?
            - gi(econ, "other_deductions_cents", path)?)
    }

    /// Subscribe & Save forecast. The retention curve is a required,
    /// seller-set assumption: expected subscription orders per cycle.
    /// Seller funding is a % of the (GST-inclusive) price; Amazon
    /// funds a further 5% when a delivery holds 5+ items — that part
    /// is Amazon's money, recorded, not charged to the seller.
    pub fn sns_forecast(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let econ = req
            .get("economics")
            .ok_or("missing required input: sns.economics")?;
        let per_order = contribution(econ, "sns.economics")?;
        let price = gi(econ, "price_cents", "sns.economics")?;
        let funding_bp = gi(&req, "seller_funding_bp", "sns")?;
        let curve = req
            .get("retention_curve")
            .and_then(|v| v.as_array())
            .ok_or(
                "missing required input: sns.retention_curve — a seller-set retention curve is an explicit assumption of every S&S plan (Amazon publishes no churn figure); a plan without one cannot be emitted",
            )?;
        if curve.is_empty() {
            return Err("invalid input: sns.retention_curve (non-empty array expected)".into());
        }
        let items_in_delivery = gi(&req, "items_in_delivery", "sns")?;
        let amazon_funding_bp: i64 = if items_in_delivery >= 5 { 500 } else { 0 };
        let funding_per_order = round_div(price as i128 * funding_bp as i128, 10_000);
        let mut total_orders: i64 = 0;
        let mut forecast: i64 = 0;
        for cycle in curve {
            let orders = cycle
                .as_i64()
                .ok_or("invalid input: sns.retention_curve (integers expected)")?;
            total_orders += orders;
            forecast += orders * (per_order - funding_per_order);
        }
        Ok(json!({
            "mechanic": "subscribe_and_save",
            "contribution_per_order_cents": per_order,
            "seller_funding_cents_per_order": funding_per_order,
            "amazon_funding_bp": amazon_funding_bp,
            "expected_orders": total_orders,
            "forecast_net_cents": forecast,
            "assumptions": {
                "retention_curve": curve,
                "note": "retention curve is seller-set; Amazon publishes no subscriber lifetime/churn figure"
            }
        })
        .to_string())
    }

    /// A+ comparison-chart cross-sell forecast: sessions × conversion
    /// × evidenced lift × contribution. The lift is validated to the
    /// 3–10% agency split-test range (DESIGN §10); Amazon's "up to
    /// 8%/20%" marketing ceilings are excluded by construction.
    pub fn aplus_forecast(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let lift_bp = gi(&req, "lift_bp", "aplus")?;
        if !(300..=1_000).contains(&lift_bp) {
            return Err(format!(
                "invalid input: aplus.lift_bp {lift_bp} — forecasts use the evidenced 3-10% agency split-test range; Amazon marketing ceilings are excluded from forecasts by construction (DESIGN §10)"
            ));
        }
        let sessions = gi(&req, "sessions", "aplus")?;
        let conversion_bp = gi(&req, "conversion_bp", "aplus")?;
        let econ = req
            .get("economics")
            .ok_or("missing required input: aplus.economics")?;
        let per_order = contribution(econ, "aplus.economics")?;
        let base_orders = round_div(sessions as i128 * conversion_bp as i128, 10_000);
        let extra_orders = round_div(base_orders as i128 * lift_bp as i128, 10_000);
        Ok(json!({
            "mechanic": "aplus_cross_sell",
            "contribution_per_order_cents": per_order,
            "baseline_orders": base_orders,
            "incremental_orders": extra_orders,
            "forecast_net_cents": extra_orders * per_order,
            "assumptions": {"lift_bp": lift_bp, "lift_source": "agency split-test range 3-10% (DESIGN §10), not Amazon marketing ceilings"}
        })
        .to_string())
    }

    /// Virtual-bundle forecast with the cannibalisation split
    /// (DESIGN §10): referral is charged once on the bundle price,
    /// FBA fulfilment per component (nothing is kitted). A bundle
    /// whose net is positive only by ignoring cannibalisation is
    /// refused: `refused: true` with the reason named.
    pub fn bundle_forecast(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let components = req
            .get("components")
            .and_then(|v| v.as_array())
            .ok_or("missing required input: bundle.components (array expected)")?;
        if components.len() < 2 || components.len() > 5 {
            return Err("invalid input: bundle.components (2-5 components expected)".into());
        }
        let discount_bp = gi(&req, "discount_bp", "bundle")?;
        if !(100..=500).contains(&discount_bp) {
            return Err("invalid input: bundle.discount_bp (virtual bundles price 1-5% below the sum of parts, DESIGN §10)".into());
        }
        let referral_bp = gi(&req, "bundle_referral_bp", "bundle")?;
        let attach_bp = gi(&req, "attach_share_bp", "bundle")?;
        let cannibalised_bp = gi(&req, "cannibalised_share_bp", "bundle")?;
        if attach_bp + cannibalised_bp > 10_000 {
            return Err("invalid input: bundle attach + cannibalised shares exceed 100%".into());
        }
        let bundle_buyers = gi(&req, "bundle_buyers", "bundle")?;

        let sum_prices: i64 = components
            .iter()
            .map(|c| gi(c, "price_cents", "bundle.components"))
            .collect::<Result<Vec<_>, _>>()?
            .iter()
            .sum();
        let bundle_price = round_div(
            sum_prices as i128 * (10_000 - discount_bp) as i128,
            10_000,
        );
        let bundle_referral = round_div(bundle_price as i128 * referral_bp as i128, 10_000);
        let mut bundle_costs = bundle_referral;
        let mut separate_contribution = 0i64;
        for c in components {
            // FBA per component, landed per component, and the
            // other per-unit deductions per component — the bundle
            // contribution must be computed on the same basis as
            // the separate contribution (which subtracts them via
            // contribution()); omitting them inflated the bundle
            // profit and the cannibalisation delta.
            bundle_costs += gi(c, "fba_cents", "bundle.components")?
                + gi(c, "economic_landed_cents", "bundle.components")?
                + gi(c, "other_deductions_cents", "bundle.components")?;
            separate_contribution += contribution(c, "bundle.components")?;
        }
        let bundle_revenue_ex_gst = round_div(bundle_price as i128 * 10, 11);
        let bundle_contribution = bundle_revenue_ex_gst - bundle_costs;

        let attach_buyers = round_div(bundle_buyers as i128 * attach_bp as i128, 10_000);
        let cannibalised_buyers =
            round_div(bundle_buyers as i128 * cannibalised_bp as i128, 10_000);
        // Incremental buyers gain the bundle contribution; cannibalised
        // buyers would have produced the separate contribution anyway,
        // so only the delta counts for them.
        let true_net = attach_buyers * bundle_contribution
            + cannibalised_buyers * (bundle_contribution - separate_contribution);
        let naive_net = bundle_buyers * bundle_contribution;
        let refused = naive_net > 0 && true_net <= 0;
        Ok(json!({
            "mechanic": "virtual_bundle",
            "bundle_price_cents": bundle_price,
            "bundle_referral_cents": bundle_referral,
            "bundle_contribution_cents": bundle_contribution,
            "separate_contribution_cents": separate_contribution,
            "attach_buyers": attach_buyers,
            "cannibalised_buyers": cannibalised_buyers,
            "forecast_net_cents": true_net,
            "naive_net_ignoring_cannibalisation_cents": naive_net,
            "refused": refused,
            "refusal_reason": if refused {
                "bundle is positive only by ignoring cannibalisation (DESIGN §10 margin guard)"
            } else { "" }
        })
        .to_string())
    }

    /// Coupon forecast: post-June-2025 fee shape is a fixed fee plus
    /// a % of attributed sales. The AU AUD schedule is not published;
    /// the fee figures arrive as inputs labelled unverified and are
    /// carried into the plan record as such (DESIGN §10).
    pub fn coupon_forecast(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let fee_fixed = gi(&req, "fee_fixed_cents", "coupon")?;
        let fee_bp = gi(&req, "fee_bp", "coupon")?;
        let attributed_sales = gi(&req, "attributed_sales_cents", "coupon")?;
        let econ = req
            .get("economics")
            .ok_or("missing required input: coupon.economics")?;
        let per_order = contribution(econ, "coupon.economics")?;
        let attributed_orders = gi(&req, "attributed_orders", "coupon")?;
        let discount_bp = gi(&req, "discount_bp", "coupon")?;
        if !(0..=10_000).contains(&discount_bp) {
            return Err(
                "invalid input: coupon.discount_bp (basis points in 0..=10000 expected)".into(),
            );
        }
        let price = gi(econ, "price_cents", "coupon.economics")?;
        let discount_per_order = round_div(price as i128 * discount_bp as i128, 10_000);
        let fee = fee_fixed + round_div(attributed_sales as i128 * fee_bp as i128, 10_000);
        let net = attributed_orders * (per_order - discount_per_order) - fee;
        Ok(json!({
            "mechanic": "coupon",
            "coupon_fee_cents": fee,
            "fee_label": "fee figures are inputs; the AU AUD coupon schedule is not published — verify on the AU coupons dashboard before any launch recommendation (DESIGN §10)",
            "forecast_net_cents": net
        })
        .to_string())
    }

    /// The promotion-overlap hard guard (DESIGN §10): stack every
    /// live/planned vehicle's discount for one ASIN in one window
    /// (multiplicative stacking — coupons combine with concurrent
    /// promotions) and check the result against the margin floor
    /// (margin-engine rule 4, as configured). Blocked plans name
    /// every vehicle in the stack.
    pub fn overlap_check(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let vehicles = req
            .get("vehicles")
            .and_then(|v| v.as_array())
            .ok_or("missing required input: overlap.vehicles (array expected)")?;
        let margin_floor_bp = gi(&req, "margin_floor_bp", "overlap")?;
        let current_margin_bp = gi(&req, "current_margin_bp", "overlap")?;
        // Stacked discount: 1 − Π(1 − d_i), in bp with rounding at
        // each multiplication to stay in integer arithmetic.
        let mut remaining_bp: i64 = 10_000;
        let mut names: Vec<String> = vec![];
        for v in vehicles {
            let d = gi(v, "discount_bp", "overlap.vehicles")?;
            if !(0..=10_000).contains(&d) {
                return Err(
                    "invalid input: overlap.vehicles.discount_bp (basis points in 0..=10000 expected)"
                        .into(),
                );
            }
            let kind = v
                .get("kind")
                .and_then(|k| k.as_str())
                .unwrap_or("vehicle")
                .to_string();
            names.push(kind);
            remaining_bp = round_div(remaining_bp as i128 * (10_000 - d) as i128, 10_000);
        }
        let stacked_bp = 10_000 - remaining_bp;
        // A discount of d% of price removes d% of price from the
        // margin; margin is measured on ex-GST revenue (price/1.1),
        // so the margin cost of the stack is stacked_bp × 1.1 in
        // margin bp — computed exactly as stacked price share over
        // ex-GST revenue share.
        let margin_cost_bp = round_div(stacked_bp as i128 * 11, 10);
        let post_margin_bp = current_margin_bp - margin_cost_bp;
        let blocked = post_margin_bp < margin_floor_bp;
        Ok(json!({
            "stacked_discount_bp": stacked_bp,
            "post_stack_margin_bp": post_margin_bp,
            "margin_floor_bp": margin_floor_bp,
            "overlap_guard": if blocked { "blocked" } else { "clear" },
            "vehicles": names,
            "detail": if blocked {
                "stacked discount pushes the ASIN below its margin floor; the plan cannot be marked actionable until the overlap is removed or Ove signs off the stacked margin in the plan record (DESIGN §10)"
            } else { "" }
        })
        .to_string())
    }
}

fn wrap(f: fn(&str) -> Result<String, String>, request_json: String) -> String {
    match f(&request_json) {
        Ok(out) => out,
        Err(e) => json!({ "error": e }).to_string(),
    }
}

/// Subscribe & Save forecast (JSON in/out).
#[rustler::nif]
fn sns_forecast(request_json: String) -> String {
    wrap(engine::sns_forecast, request_json)
}

/// A+ cross-sell forecast (JSON in/out).
#[rustler::nif]
fn aplus_forecast(request_json: String) -> String {
    wrap(engine::aplus_forecast, request_json)
}

/// Virtual-bundle forecast with cannibalisation split (JSON in/out).
#[rustler::nif]
fn bundle_forecast(request_json: String) -> String {
    wrap(engine::bundle_forecast, request_json)
}

/// Coupon forecast (JSON in/out).
#[rustler::nif]
fn coupon_forecast(request_json: String) -> String {
    wrap(engine::coupon_forecast, request_json)
}

/// Promotion-overlap stacking guard (JSON in/out).
#[rustler::nif]
fn overlap_check(request_json: String) -> String {
    wrap(engine::overlap_check, request_json)
}

rustler::init!(
    "Elixir.CosmoHost.Storefront.Native.Upsell",
    [
        sns_forecast,
        aplus_forecast,
        bundle_forecast,
        coupon_forecast,
        overlap_check
    ]
);

#[cfg(test)]
mod tests {
    use super::engine;
    use serde_json::json;

    fn econ(price: i64, landed: i64, referral: i64, fba: i64) -> serde_json::Value {
        json!({
            "price_cents": price,
            "revenue_ex_gst_cents": (price * 10 + 5) / 11,
            "economic_landed_cents": landed,
            "referral_cents": referral,
            "fba_cents": fba,
            "other_deductions_cents": 0
        })
    }

    #[test]
    fn sns_requires_a_retention_curve() {
        let err = engine::sns_forecast(
            &json!({"economics": econ(3000, 1200, 390, 600), "seller_funding_bp": 500, "items_in_delivery": 1})
                .to_string(),
        )
        .unwrap_err();
        assert!(err.contains("retention_curve"), "{err}");
    }

    #[test]
    fn sns_forecast_with_curve() {
        let out = engine::sns_forecast(
            &json!({
                "economics": econ(3000, 1200, 390, 600),
                "seller_funding_bp": 500,
                "items_in_delivery": 6,
                "retention_curve": [10, 8, 6]
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        // contribution = 2727 − 1200 − 390 − 600 = 537; funding = 5% of 3000 = 150.
        assert_eq!(v["contribution_per_order_cents"], json!(537));
        assert_eq!(v["forecast_net_cents"], json!(24 * (537 - 150)));
        assert_eq!(v["amazon_funding_bp"], json!(500));
    }

    #[test]
    fn aplus_rejects_amazon_marketing_ceilings() {
        let err = engine::aplus_forecast(
            &json!({"economics": econ(3000, 1200, 390, 600), "sessions": 1000, "conversion_bp": 500, "lift_bp": 2000})
                .to_string(),
        )
        .unwrap_err();
        assert!(err.contains("marketing ceilings"), "{err}");
    }

    #[test]
    fn bundle_positive_only_by_ignoring_cannibalisation_is_refused() {
        // Two components, thin contributions: separately they earn
        // 2 × 537 = 1074 per pair-buyer; the 5% bundle discount plus
        // double FBA makes the bundle contribution lower, so with
        // mostly cannibalised buyers the true net goes negative while
        // the naive figure stays positive.
        let out = engine::bundle_forecast(
            &json!({
                "components": [econ(3000, 1200, 390, 600), econ(3000, 1200, 390, 600)],
                "discount_bp": 500,
                "bundle_referral_bp": 1300,
                "attach_share_bp": 1000,
                "cannibalised_share_bp": 9000,
                "bundle_buyers": 100
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["refused"], json!(true), "bundle output: {v}");
        assert!(v["naive_net_ignoring_cannibalisation_cents"].as_i64().unwrap() > 0);
        assert!(v["forecast_net_cents"].as_i64().unwrap() <= 0);
    }

    #[test]
    fn bundle_contribution_carries_the_other_deductions() {
        // F-10: the bundle contribution omitted other_deductions
        // while the separate contribution subtracted them,
        // inflating bundle profit by the components' deductions.
        let mut component = econ(3000, 1200, 390, 600);
        component["other_deductions_cents"] = json!(100);
        let out = engine::bundle_forecast(
            &json!({
                "components": [component.clone(), component],
                "discount_bp": 100,
                "bundle_referral_bp": 1300,
                "attach_share_bp": 5000,
                "cannibalised_share_bp": 5000,
                "bundle_buyers": 10
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        // price 5940 after the 1% bundle discount; revenue ex-GST
        // 5400; costs 772 referral + 2 x (600 + 1200 + 100).
        assert_eq!(v["bundle_contribution_cents"], json!(828), "bundle output: {v}");
        assert_eq!(v["separate_contribution_cents"], json!(874), "bundle output: {v}");
    }

    #[test]
    fn overlap_rejects_a_negative_discount() {
        // F-57: a negative discount_bp would multiply the
        // remaining margin above 100% and invert the guard.
        let err = engine::overlap_check(
            &json!({
                "vehicles": [{"kind": "coupon", "discount_bp": -500}],
                "margin_floor_bp": 1000,
                "current_margin_bp": 3000
            })
            .to_string(),
        )
        .unwrap_err();
        assert!(err.contains("discount_bp"), "{err}");
    }

    #[test]
    fn overlap_stacks_multiplicatively_and_blocks() {
        // W5.2 fixture shape: 10% coupon + 15% deal on one ASIN.
        let out = engine::overlap_check(
            &json!({
                "vehicles": [
                    {"kind": "coupon", "discount_bp": 1000},
                    {"kind": "deal", "discount_bp": 1500}
                ],
                "margin_floor_bp": 1000,
                "current_margin_bp": 3000
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        // stacked = 1 − 0.9 × 0.85 = 23.5% of price = 25.85% of
        // ex-GST revenue → post margin 3000 − 2585 = 415 < 1000.
        assert_eq!(v["stacked_discount_bp"], json!(2350));
        assert_eq!(v["overlap_guard"], json!("blocked"));
        assert_eq!(v["vehicles"], json!(["coupon", "deal"]));

        // Removing one vehicle clears it.
        let out = engine::overlap_check(
            &json!({
                "vehicles": [{"kind": "coupon", "discount_bp": 1000}],
                "margin_floor_bp": 1000,
                "current_margin_bp": 3000
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["overlap_guard"], json!("clear"));
    }
}
