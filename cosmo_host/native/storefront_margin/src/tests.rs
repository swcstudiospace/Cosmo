//! Conformance tests (DESIGN §2.5): the RESEARCH worked examples are
//! regression fixtures reproduced to the cent. Fixture values are
//! labelled FIXTURE in their provenance fields, per DESIGN §2.3.

use serde_json::{json, Value};

use crate::engine;

fn eval(request: Value) -> Value {
    let out = engine::evaluate(&request.to_string()).expect("evaluation should succeed");
    serde_json::from_str(&out).expect("engine output is JSON")
}

fn thresholds() -> Value {
    json!({
        "min_net_cents": 500, "min_per_kg_cents": 800, "margin_floor_bp": 1000,
        "shape_price_cents": 6000, "shape_gap_bp": 2500, "stress_bp": 500,
        "freight_near_zero_cents": 100
    })
}

/// RESEARCH §2.7 Example A: USD 30 electronics accessory → A$99 AU.
/// Net A$6.83/unit at 7.6% — under the shipped defaults this is a
/// kill by rule 4 (margin floor), deliberately (DESIGN §2.5).
fn example_a() -> Value {
    json!({
        "units": 20,
        "goods": {"price_cents": 3000, "currency": "USD"},
        "fx": {"rate_micros": 1538400, "rail_bp": 0},
        "payment_fee_bp": 0, "agent_commission_bp": 0, "qc_total_cents": 0,
        "freight_quote": {"mode": "consolidator", "basis": "per_kg", "amount_cents": 1100,
            "source": "FIXTURE RESEARCH §2.7 Example A (consolidator >=8 kg tier, USD 11.00/kg)",
            "quoted_at": "2026-12-29"},
        "weight_grams_per_unit": 600,
        "insurance_bp": 0,
        "duty": {"rate_bp": 0, "coo_in_hand": false, "anti_dumping_bp": 0},
        "border": {"broker_cents": 0, "port_local_cents": 0},
        "gst_registered": true,
        "provenance_sufficient": true,
        "mandatory_standard_class": false,
        "thresholds": thresholds(),
        "sell": {
            "price_cents": 9900, "delivery_cents": 0,
            "category": "electronics_accessories",
            "fba": {"size_tier": "parcel"},
            "storage": {"volume_m3_micros_per_unit": 2000, "months": 1, "season": "jan_sep", "oversize": false},
            "prep_cents_per_unit": 150,
            "plan": {"monthly_cents": 4995, "monthly_unit_volume": null},
            "returns_allowance_bp": 300,
            "compliance": {"state": "checked", "cost_cents_per_unit": 0},
            "removal_cents_per_unit": 0, "disposal_cents_per_unit": 0,
            "au_lowest_price_cents": null
        }
    })
}

#[test]
fn example_a_reproduces_to_the_cent() {
    let out = eval(example_a());
    assert_eq!(out["economic_landed_cents_per_unit"], json!(5781));
    // The batch customs value (A$923.04) sits under the A$1,000
    // low-value threshold, so no import GST is charged at the border
    // (DESIGN §2.1 F7; RESEARCH §1.5). RESEARCH's "(5.63)" line is
    // its own approximation against a per-unit VoTI; for a
    // GST-registered seller import GST is cash-flow only and never
    // enters the net either way.
    assert_eq!(out["import_gst_cents_per_unit"], json!(0));
    let codes: Vec<&str> = out["warnings"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|w| w["code"].as_str())
        .collect();
    assert!(codes.contains(&"below_a1000_threshold"));
    assert_eq!(out["sell"]["referral_cents"], json!(1337));
    assert_eq!(out["sell"]["fba_cents"], json!(922));
    assert_eq!(out["net_cents_per_unit"], json!(683));
    assert_eq!(out["margin_bp"], json!(759));
    assert_eq!(out["roi_bp"], json!(1181));
    assert_eq!(out["verdict"], json!("kill"));
    assert_eq!(out["kill_rule"], json!(4));
    assert_eq!(out["rules_fired"], json!([4]));
}

/// RESEARCH §2.7 Example B: USD 12 → A$39.95 loses A$2.83/unit.
/// First firing rule is 2 (minimum absolute margin); rules 3 and 4
/// also fire. (RESEARCH's printed "profit before returns" of −1.02
/// comes from unrounded intermediates; under the examples' own
/// line-rounded convention the net — the §2.5 conformance figure —
/// is exactly −2.83.)
#[test]
fn example_b_reproduces_to_the_cent() {
    let mut req = example_a();
    req["units"] = json!(10);
    req["goods"]["price_cents"] = json!(1200);
    req["freight_quote"]["amount_cents"] = json!(1550);
    req["weight_grams_per_unit"] = json!(200);
    req["sell"]["price_cents"] = json!(3995);
    req["sell"]["category"] = json!("home_and_kitchen");
    req["sell"]["fba"]["size_tier"] = json!("standard_parcel");
    req["sell"]["returns_allowance_bp"] = json!(500);
    let out = eval(req);
    assert_eq!(out["economic_landed_cents_per_unit"], json!(2473));
    assert_eq!(out["sell"]["referral_cents"], json!(519));
    assert_eq!(out["sell"]["fba_cents"], json!(734));
    assert_eq!(out["net_cents_per_unit"], json!(-283));
    assert_eq!(out["verdict"], json!("kill"));
    assert_eq!(out["kill_rule"], json!(2));
    let fired = out["rules_fired"].as_array().unwrap();
    assert!(fired.contains(&json!(2)) && fired.contains(&json!(4)));
}

/// RESEARCH §1.5 drinkware landed fixture: 500 units × USD 4.00 FOB,
/// LCL sea, ChAFTA CoO in hand. Cash A$8.72 / economic A$8.05 per
/// unit; without the CoO, +A$0.34/unit.
fn drinkware(coo_in_hand: bool) -> Value {
    json!({
        "units": 500,
        "goods": {"price_cents": 400, "currency": "USD"},
        "fx": {"rate_micros": 1538400, "rail_bp": 0},
        "payment_fee_bp": 299, "agent_commission_bp": 0, "qc_total_cents": 30900,
        "freight_quote": {"mode": "sea_lcl", "basis": "per_cbm", "amount_cents": 8000,
            "cbm_milli_per_unit": 4,
            "source": "FIXTURE RESEARCH §1.5 drinkware (LCL USD 80/CBM, 2 CBM)",
            "quoted_at": "2026-12-29"},
        "weight_grams_per_unit": 400,
        "insurance_bp": 40,
        "duty": {"rate_bp": 500, "coo_in_hand": coo_in_hand, "anti_dumping_bp": 0},
        "border": {"broker_cents": 0, "port_local_cents": 0},
        "gst_registered": true,
        "provenance_sufficient": true,
        "mandatory_standard_class": false,
        "thresholds": thresholds()
    })
}

#[test]
fn drinkware_landed_fixture() {
    let out = eval(drinkware(true));
    assert_eq!(out["verdict"], json!("landed_only"));
    assert_eq!(out["lines"]["goods_aud_total"], json!(307680));
    assert_eq!(out["lines"]["payment_fee_total"], json!(9200));
    assert_eq!(out["lines"]["freight_aud_total"], json!(24614));
    assert_eq!(out["lines"]["insurance_total"], json!(1462));
    assert_eq!(out["lines"]["duty_total"], json!(0));
    assert_eq!(out["lines"]["import_gst_total"], json!(33376));
    assert_eq!(out["lines"]["ipc_total"], json!(5000));
    assert_eq!(out["lines"]["biosecurity_total"], json!(7100));
    assert_eq!(out["lines"]["qc_aud_total"], json!(47537));
    assert_eq!(out["cash_landed_cents_per_unit"], json!(872));
    assert_eq!(out["economic_landed_cents_per_unit"], json!(805));

    let no_coo = eval(drinkware(false));
    assert_eq!(no_coo["lines"]["duty_total"], json!(15384));
    assert_eq!(
        no_coo["cash_landed_cents_per_unit"].as_i64().unwrap()
            - out["cash_landed_cents_per_unit"].as_i64().unwrap(),
        34,
        "no ChAFTA CoO costs +A$0.34/unit (duty + GST on the duty)"
    );
}

#[test]
fn unsourced_inputs_have_no_defaults() {
    // DESIGN §2.3: broker/port/removal/disposal are required inputs.
    let mut req = example_a();
    req["border"]
        .as_object_mut()
        .unwrap()
        .remove("broker_cents");
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(
        err.contains("border.broker_cents"),
        "error names the line: {err}"
    );

    let mut req = example_a();
    req["sell"]
        .as_object_mut()
        .unwrap()
        .remove("removal_cents_per_unit");
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(
        err.contains("sell.removal_cents_per_unit"),
        "error names the line: {err}"
    );

    let mut req = example_a();
    req.as_object_mut().unwrap().remove("freight_quote");
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(
        err.contains("freight_quote"),
        "freight is a required quote (F1): {err}"
    );
}

#[test]
fn unknown_category_and_unrowed_fba_are_errors_not_guesses() {
    let mut req = example_a();
    req["sell"]["category"] = json!("no_such_category");
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("no referral rate"), "{err}");

    let mut req = example_a();
    req["weight_grams_per_unit"] = json!(2500);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("no FBA table row"), "{err}");
}

#[test]
fn provenance_gate_is_the_first_rule() {
    let mut req = example_a();
    req["sell"]["price_cents"] = json!(19900);
    req["sell"]["category"] = json!("consumer_electronics");
    req["provenance_sufficient"] = json!(false);
    let out = eval(req);
    assert_eq!(out["verdict"], json!("kill"));
    assert_eq!(out["kill_rule"], json!(1));
}

#[test]
fn unchecked_compliance_cost_gates_instead_of_passing() {
    let mut req = example_a();
    req["sell"]["price_cents"] = json!(19900);
    req["sell"]["category"] = json!("consumer_electronics");
    // Comfortably passing numbers (see provenance test shape).
    let out = eval(req.clone());
    assert_eq!(out["verdict"], json!("pass"));

    req["sell"]["compliance"] = json!({"state": "not_yet_checked"});
    req["mandatory_standard_class"] = json!(true);
    let out = eval(req);
    assert_eq!(out["verdict"], json!("gated"));
    assert_eq!(out["kill_rule"], Value::Null);
}

#[test]
fn break_even_shape_rule_needs_a_known_au_lowest() {
    // A cheap, light, high-margin item under A$60: passes rules 2–4.
    let mut req = example_a();
    req["goods"]["price_cents"] = json!(500);
    req["freight_quote"] = json!({"mode": "consolidator", "basis": "per_unit", "amount_cents": 100,
        "source": "FIXTURE shape test", "quoted_at": "2026-12-29"});
    req["weight_grams_per_unit"] = json!(70);
    req["sell"]["price_cents"] = json!(5000);
    req["sell"]["category"] = json!("consumer_electronics");
    req["sell"]["fba"]["size_tier"] = json!("small_envelope");
    let out = eval(req.clone());
    assert_eq!(
        out["verdict"],
        json!("pass"),
        "no AU lowest known: rule 5 cannot fire"
    );

    req["sell"]["au_lowest_price_cents"] = json!(4500);
    let out = eval(req);
    assert_eq!(out["verdict"], json!("kill"));
    assert_eq!(out["kill_rule"], json!(5));
}

#[test]
fn gst_unregistered_moves_import_gst_into_economic_cost() {
    let mut req = drinkware(true);
    req["gst_registered"] = json!(false);
    let out = eval(req);
    // Economic landed now carries the GST: cash == economic.
    assert_eq!(out["economic_landed_cents_per_unit"], json!(872));
    assert_eq!(out["cash_landed_cents_per_unit"], json!(872));
    let codes: Vec<&str> = out["warnings"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|w| w["code"].as_str())
        .collect();
    assert!(codes.contains(&"gst_unregistered_import_gst_in_cost"));
}

#[test]
fn zero_weight_is_a_named_error_not_a_panic() {
    // F-11: a zero chargeable weight divided by zero in the
    // per-kg figures; it must refuse by name.
    let mut req = example_a();
    req["weight_grams_per_unit"] = json!(0);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("weight_grams_per_unit"), "{err}");
}

#[test]
fn non_integer_dims_are_rejected_not_dropped() {
    // F-12: a string dim silently dropped by filter_map would
    // understate the volumetric weight; it must refuse by name.
    let mut req = example_a();
    req["dims_cm"] = json!(["30", 20, 10]);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("dims_cm"), "{err}");
}

#[test]
fn negative_goods_price_and_zero_fx_are_named_errors() {
    // F-40/F-49: money inputs are range-validated before any
    // arithmetic.
    let mut req = example_a();
    req["goods"]["price_cents"] = json!(-5);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("goods.price_cents"), "{err}");

    let mut req = example_a();
    req["fx"]["rate_micros"] = json!(0);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("fx.rate_micros"), "{err}");

    let mut req = example_a();
    req["payment_fee_bp"] = json!(10_001);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("payment_fee_bp"), "{err}");
}

#[test]
fn malformed_dims_length_is_an_error_not_a_fallback() {
    // F-77: dims present with the wrong shape must not silently
    // fall back to actual weight.
    let mut req = example_a();
    req["dims_cm"] = json!([30, 20]);
    let err = engine::evaluate(&req.to_string()).unwrap_err();
    assert!(err.contains("dims_cm"), "{err}");
}
