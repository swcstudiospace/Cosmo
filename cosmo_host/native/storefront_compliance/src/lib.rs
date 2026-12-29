//! `storefront_compliance` — the §3 provenance/compliance rules:
//! provenance-tier derivation from document metadata, the AU
//! mandatory-standards checklist definitions and evaluation,
//! gate-configurability arithmetic (invoice age / units / coverage),
//! the disease-claim and restricted-product screens, the DDP
//! undervaluation red flag, and the condition-mapping guard.
//!
//! The crate evaluates *recorded facts* against rules. Recording
//! facts is Elixir/human work; no judgement call lives here, and no
//! function in this crate creates, edits or completes a document —
//! the §3.4.1 hard line is structural, not a policy flag.

use serde_json::json;

mod engine {
    use serde_json::{json, Value};

    fn field<'a>(v: &'a Value, key: &str, path: &str) -> Result<&'a Value, String> {
        v.get(key)
            .ok_or_else(|| format!("missing required input: {path}.{key}"))
    }

    fn req_bool(v: &Value, key: &str, path: &str) -> Result<bool, String> {
        field(v, key, path)?
            .as_bool()
            .ok_or_else(|| format!("invalid input: {path}.{key} (boolean expected)"))
    }

    fn req_i64(v: &Value, key: &str, path: &str) -> Result<i64, String> {
        field(v, key, path)?
            .as_i64()
            .ok_or_else(|| format!("invalid input: {path}.{key} (integer expected)"))
    }

    fn parse(s: &str) -> Result<Value, String> {
        serde_json::from_str(s).map_err(|e| format!("request is not valid JSON: {e}"))
    }

    // --------------------------------------------------------------
    // Provenance tiers (DESIGN §3.1).

    /// Derive the provenance tier from one document's recorded
    /// metadata. `invoice_grade` requires every invoice criterion;
    /// anything short of that with a real document present is
    /// `receipt_only`; no document is `none`. The reasons list names
    /// every failed criterion — the tier is never a bare label.
    pub fn derive_tier(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let doc_kind = field(&req, "doc_kind", "provenance")?
            .as_str()
            .ok_or("invalid input: provenance.doc_kind (string expected)")?;
        if doc_kind == "none" {
            return Ok(
                json!({"tier": "none", "reasons": ["no supply-chain document recorded"]})
                    .to_string(),
            );
        }
        // Receipt-class documents can never be invoice-grade, however
        // complete their metadata (§3.1): Amazon routinely rejects
        // them for gating and authenticity.
        const RECEIPT_CLASS: [&str; 5] = [
            "receipt",
            "order_confirmation",
            "packing_slip",
            "pro_forma",
            "quote",
        ];
        if RECEIPT_CLASS.contains(&doc_kind) {
            return Ok(json!({
                "tier": "receipt_only",
                "reasons": [format!("{doc_kind} is a receipt-class document, not a commercial invoice")]
            })
            .to_string());
        }
        if doc_kind != "invoice" {
            return Ok(json!({
                "tier": "receipt_only",
                "reasons": [format!("document kind {doc_kind:?} is not a commercial invoice")]
            })
            .to_string());
        }
        let mut failures: Vec<String> = vec![];
        if !req_bool(&req, "supplier_identity_visible", "provenance")? {
            failures.push("supplier name/address/contact not visible on the document".into());
        }
        if !req_bool(&req, "buyer_name_exact_match", "provenance")? {
            failures.push("buyer name/address does not exactly match Seller Central".into());
        }
        if !req_bool(&req, "dated", "provenance")? {
            failures.push("document is undated".into());
        }
        if !req_bool(&req, "product_identifiable", "provenance")? {
            failures.push("product on the document is not identifiable as the ASIN".into());
        }
        if !req_bool(&req, "pricing_only_redaction", "provenance")? {
            failures.push("redaction beyond pricing (or an edited document) — only pricing redaction on a genuine document is recordable (§3.4.1)".into());
        }
        let units_on_doc = req_i64(&req, "units_on_doc", "provenance")?;
        let units_needed = req_i64(&req, "units_needed", "provenance")?;
        if units_needed <= 0 || units_on_doc <= 0 {
            // No stated lot size (or no units on the document) is
            // not full coverage: 0 < 0 is false, so without this
            // guard an invoice carrying no quantities at all would
            // grade invoice_grade with zero documented coverage.
            failures.push(
                "no unit quantities stated — unit coverage of the lot cannot be established"
                    .to_string(),
            );
        } else if units_on_doc < units_needed {
            failures.push(format!(
                "document covers {units_on_doc} units, fewer than the {units_needed} in the lot"
            ));
        }
        let tier = if failures.is_empty() {
            "invoice_grade"
        } else {
            "receipt_only"
        };
        Ok(json!({"tier": tier, "reasons": failures}).to_string())
    }

    // --------------------------------------------------------------
    // Gate arithmetic (DESIGN §3.2): invoice age against the two
    // readiness windows, unit minimums, lot coverage.

    pub fn gate_arithmetic(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let age_days = req_i64(&req, "doc_age_days", "gate")?;
        let max_age = req_i64(&req, "invoice_max_age_days", "gate")?;
        let appeal_age = req_i64(&req, "appeal_max_age_days", "gate")?;
        let units_on_doc = req_i64(&req, "units_on_doc", "gate")?;
        let min_units = req_i64(&req, "invoice_min_units", "gate")?;
        let units_needed = req_i64(&req, "units_needed", "gate")?;
        Ok(json!({
            "age_days": age_days,
            "within_application_window": age_days <= max_age,
            "within_appeal_window": age_days <= appeal_age,
            "units_ok": units_on_doc >= min_units,
            "coverage_ok": units_on_doc >= units_needed,
            "config_used": {
                "invoice_max_age_days": max_age,
                "appeal_max_age_days": appeal_age,
                "invoice_min_units": min_units
            }
        })
        .to_string())
    }

    // --------------------------------------------------------------
    // Mandatory-standards checklist (DESIGN §3.3). The class/item
    // definitions are data here; evaluation is over recorded facts.

    pub fn checklist_template() -> Value {
        json!({
            "electrical_wireless": [
                "RCM mark and compliance folder",
                "EESS responsible-supplier registration (in-scope equipment)",
                "ACMA radiocommunications/EMC compliance"
            ],
            "button_coin_batteries": [
                "Secure battery compartment (child-resistant)",
                "Required warning labels present"
            ],
            "childrens_products": [
                "Toy safety AS/NZS ISO 8124.1 (toys for <=36 months)",
                "Electric toy safety AS/NZS 62115 where applicable",
                "Nightwear flammability and labelling where applicable",
                "Product-specific standard (cots, prams, restraints, helmets, aquatic toys) where applicable"
            ],
            "cosmetics": [
                "Ingredient labelling information standard (INCI, descending order)",
                "AICIS introduction obligations assessed",
                "No therapeutic claims (TGA/ARTG territory)"
            ],
            "food_supplements": [
                "FSANZ Food Standards Code (ingredients, allergens, NIP, date marking, country of origin)",
                "DAFF/BICON import permit position for high-risk foods",
                "No disease claims in listing or on packaging (Amazon AU ban + TGA)"
            ],
            "recalls_bans": [
                "ACCC/Product Safety Australia recall list checked",
                "Product Safety Australia ban list checked",
                "Amazon AU restricted-products index checked",
                "FBA prohibited list checked"
            ]
        })
    }

    /// Evaluate recorded checklist results for one product: every
    /// item of every applicable class must be `pass` with an
    /// evidence reference before the checklist is complete; a `fail`
    /// anywhere fails the whole checklist (and holds the candidate).
    pub fn evaluate_checklist(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let items = field(&req, "items", "checklist")?
            .as_array()
            .ok_or("invalid input: checklist.items (array expected)")?;
        let mut failing = vec![];
        let mut missing = vec![];
        for item in items {
            let class = item.get("class").and_then(|v| v.as_str()).unwrap_or("");
            let name = item.get("item").and_then(|v| v.as_str()).unwrap_or("");
            let result = item
                .get("result")
                .and_then(|v| v.as_str())
                .unwrap_or("not_checked");
            let evidence = item
                .get("evidence_ref")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            match result {
                "fail" => failing.push(format!("{class}: {name}")),
                "pass" => {
                    if evidence.is_empty() {
                        missing.push(format!(
                            "{class}: {name} (passed without an evidence reference)"
                        ));
                    }
                }
                _ => missing.push(format!("{class}: {name}")),
            }
        }
        let verdict = if !failing.is_empty() {
            "fail"
        } else if !missing.is_empty() {
            "incomplete"
        } else {
            "pass"
        };
        Ok(json!({
            "verdict": verdict,
            "failing": failing,
            "missing": missing,
            "complete": verdict == "pass"
        })
        .to_string())
    }

    // --------------------------------------------------------------
    // Content screens (DESIGN §3.3/§3.4): disease claims and
    // restricted-product keywords over listing text. Findings are
    // recorded facts for a human; the composer refuses on them.

    const DISEASE_CLAIMS: [&str; 12] = [
        "cures",
        "cure for",
        "treats",
        "treatment for",
        "prevents",
        "prevention of",
        "diagnoses",
        "heals",
        "remedy for",
        "anti-cancer",
        "anti cancer",
        "lowers blood pressure",
    ];

    const RESTRICTED_KEYWORDS: [&str; 10] = [
        "laser pointer",
        "replica",
        "counterfeit",
        "inspired by",
        "designer copy",
        "tobacco",
        "e-cigarette",
        "vape",
        "surveillance camera hidden",
        "pepper spray",
    ];

    /// Word-sequence matching for the screens: bare substring
    /// matching refuses benign copy ("cures" inside "manicures")
    /// and misses joined variants ("anticancer"). A term matches
    /// when its words appear contiguously in the text's words, or
    /// when its words joined equal one whole text word.
    fn term_matches(text_words: &[String], term: &str) -> bool {
        let term_words: Vec<String> = term
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| !w.is_empty())
            .map(|w| w.to_string())
            .collect();
        if term_words.is_empty() || term_words.len() > text_words.len() {
            // A single-word term also matches its joined form
            // against one whole word (handled below for len 1);
            // longer terms need a window.
            if term_words.len() != 1 {
                return false;
            }
        }
        if term_words.len() == 1 {
            let joined = &term_words[0];
            return text_words.iter().any(|w| w == joined);
        }
        if text_words
            .windows(term_words.len())
            .any(|window| window == term_words.as_slice())
        {
            return true;
        }
        // Joined variant: "anti cancer" / "anti-cancer" written
        // as one word ("anticancer").
        let joined: String = term_words.concat();
        text_words.iter().any(|w| w == &joined)
    }

    pub fn screen_text(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let text = field(&req, "text", "screen")?
            .as_str()
            .ok_or("invalid input: screen.text (string expected)")?
            .to_lowercase();
        let text_words: Vec<String> = text
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| !w.is_empty())
            .map(|w| w.to_string())
            .collect();
        let mut findings = vec![];
        for claim in DISEASE_CLAIMS {
            if term_matches(&text_words, claim) {
                findings.push(json!({"kind": "disease_claim", "matched": claim,
                    "rule": "Amazon AU bans disease claims in listing or on packaging; therapeutic claims are TGA territory (§3.3)"}));
            }
        }
        for kw in RESTRICTED_KEYWORDS {
            if term_matches(&text_words, kw) {
                findings.push(json!({"kind": "restricted_keyword", "matched": kw,
                    "rule": "restricted-products / hard-line screen (§3.3, §3.4.4)"}));
            }
        }
        Ok(json!({"findings": findings, "clear": findings.is_empty()}).to_string())
    }

    // --------------------------------------------------------------
    // DDP red flag (DESIGN §3.4.12): a forwarder acting as importer
    // of record on a suspiciously low all-in DDP quote holds the
    // shipment. Qualitative by design — no invented number.

    pub fn ddp_flag(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let incoterm = field(&req, "incoterm", "ddp")?
            .as_str()
            .ok_or("invalid input: ddp.incoterm (string expected)")?;
        let forwarder_is_importer = req_bool(&req, "forwarder_is_importer_of_record", "ddp")?;
        let suspiciously_low = req_bool(&req, "all_in_price_suspiciously_low", "ddp")?;
        let flagged =
            incoterm.eq_ignore_ascii_case("DDP") && forwarder_is_importer && suspiciously_low;
        Ok(json!({
            "flagged": flagged,
            "reason": if flagged {
                "DDP arrangement with the forwarder as importer of record on a suspiciously low all-in quote: undervaluation red flag — hold pending own-broker / DAP-FOB restructure (§3.4.12)"
            } else {
                ""
            }
        })
        .to_string())
    }

    // --------------------------------------------------------------
    // Condition guard (DESIGN §1.4): "bought at retail" never maps
    // to condition New automatically. Only factory-new, unopened,
    // undamaged stock may carry a New assertion.

    pub fn condition_guard(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let source = field(&req, "source_kind", "condition")?
            .as_str()
            .ok_or("invalid input: condition.source_kind (string expected)")?;
        let opened = req_bool(&req, "opened", "condition")?;
        let damaged = req_bool(&req, "damaged", "condition")?;
        let may_assert_new = source == "factory_new" && !opened && !damaged;
        let reason = if may_assert_new {
            "factory-new, unopened, undamaged"
        } else if source == "retail_purchase" {
            "retail-bought stock never maps to condition New automatically (§1.4)"
        } else if opened || damaged {
            "opened or damaged stock cannot be asserted New"
        } else {
            "source kind does not establish factory-new condition"
        };
        Ok(json!({"may_assert_new": may_assert_new, "reason": reason}).to_string())
    }
}

fn wrap(f: fn(&str) -> Result<String, String>, request_json: String) -> String {
    match f(&request_json) {
        Ok(out) => out,
        Err(e) => json!({ "error": e }).to_string(),
    }
}

/// Derive a provenance tier from document metadata (JSON in/out).
#[rustler::nif]
fn derive_tier(request_json: String) -> String {
    wrap(engine::derive_tier, request_json)
}

/// Gate-configurability arithmetic (JSON in/out).
#[rustler::nif]
fn gate_arithmetic(request_json: String) -> String {
    wrap(engine::gate_arithmetic, request_json)
}

/// Evaluate recorded mandatory-standards checklist items (JSON in/out).
#[rustler::nif]
fn evaluate_checklist(request_json: String) -> String {
    wrap(engine::evaluate_checklist, request_json)
}

/// The §3.3 checklist class/item definitions as JSON data.
#[rustler::nif]
fn checklist_template() -> String {
    engine::checklist_template().to_string()
}

/// Screen listing text for disease claims / restricted keywords.
#[rustler::nif]
fn screen_text(request_json: String) -> String {
    wrap(engine::screen_text, request_json)
}

/// The DDP undervaluation red-flag rule (JSON in/out).
#[rustler::nif]
fn ddp_flag(request_json: String) -> String {
    wrap(engine::ddp_flag, request_json)
}

/// The condition-mapping guard (JSON in/out).
#[rustler::nif]
fn condition_guard(request_json: String) -> String {
    wrap(engine::condition_guard, request_json)
}

rustler::init!("Elixir.CosmoHost.Storefront.Native.Compliance");

#[cfg(test)]
mod tests {
    use super::engine;
    use serde_json::json;

    fn invoice(extra: serde_json::Value) -> String {
        let mut base = json!({
            "doc_kind": "invoice",
            "supplier_identity_visible": true,
            "buyer_name_exact_match": true,
            "dated": true,
            "product_identifiable": true,
            "pricing_only_redaction": true,
            "units_on_doc": 500,
            "units_needed": 500
        });
        base.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        engine::derive_tier(&base.to_string()).unwrap()
    }

    #[test]
    fn complete_invoice_is_invoice_grade() {
        let v: serde_json::Value = serde_json::from_str(&invoice(json!({}))).unwrap();
        assert_eq!(v["tier"], json!("invoice_grade"));
    }

    #[test]
    fn invoice_without_unit_quantities_is_not_invoice_grade() {
        // F-2: 0 < 0 is false — without an explicit guard, an
        // invoice carrying no quantities graded invoice_grade
        // with zero documented lot coverage.
        let v: serde_json::Value =
            serde_json::from_str(&invoice(json!({"units_on_doc": 0, "units_needed": 0}))).unwrap();
        assert_eq!(v["tier"], json!("receipt_only"));
        let reasons = v["reasons"].to_string();
        assert!(reasons.contains("unit coverage"), "{reasons}");
    }

    #[test]
    fn screen_matches_words_not_substrings() {
        // F-67: "cures" inside "manicures" is not a disease
        // claim; the joined variant "anticancer" is one.
        let clear = engine::screen_text(
            &json!({"text": "Professional manicures and pedicures kit"}).to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&clear).unwrap();
        assert_eq!(v["clear"], json!(true), "screen output: {v}");

        let flagged = engine::screen_text(
            &json!({"text": "Anticancer miracle tonic — cures migraines"}).to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&flagged).unwrap();
        assert_eq!(v["clear"], json!(false), "screen output: {v}");
        let matched: Vec<&str> = v["findings"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|f| f["matched"].as_str())
            .collect();
        assert!(matched.contains(&"cures"), "screen output: {v}");
        assert!(
            matched.iter().any(|m| m.contains("cancer")),
            "screen output: {v}"
        );
    }

    #[test]
    fn receipt_class_never_invoice_grade() {
        let out = engine::derive_tier(&json!({"doc_kind": "receipt"}).to_string()).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["tier"], json!("receipt_only"));
    }

    #[test]
    fn invoice_short_on_units_is_receipt_only_with_reasons() {
        let v: serde_json::Value =
            serde_json::from_str(&invoice(json!({"units_on_doc": 100}))).unwrap();
        assert_eq!(v["tier"], json!("receipt_only"));
        assert!(v["reasons"][0]
            .as_str()
            .unwrap()
            .contains("covers 100 units"));
    }

    #[test]
    fn checklist_fail_holds_and_missing_is_incomplete() {
        let out = engine::evaluate_checklist(
            &json!({"items": [
                {"class": "button_coin_batteries", "item": "Secure battery compartment (child-resistant)", "result": "fail", "evidence_ref": "check-1"},
                {"class": "recalls_bans", "item": "ACCC/Product Safety Australia recall list checked", "result": "pass", "evidence_ref": "check-2"}
            ]})
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["verdict"], json!("fail"));

        let out = engine::evaluate_checklist(
            &json!({"items": [
                {"class": "recalls_bans", "item": "ACCC/Product Safety Australia recall list checked", "result": "not_checked"}
            ]})
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["verdict"], json!("incomplete"));
    }

    #[test]
    fn disease_claim_screen_trips() {
        let out = engine::screen_text(
            &json!({"text": "This herbal blend cures insomnia and lowers blood pressure"})
                .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["clear"], json!(false));
        assert!(v["findings"].as_array().unwrap().len() >= 2);
    }

    #[test]
    fn ddp_and_condition_guards() {
        let out = engine::ddp_flag(
            &json!({"incoterm": "DDP", "forwarder_is_importer_of_record": true, "all_in_price_suspiciously_low": true})
                .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["flagged"], json!(true));

        let out = engine::condition_guard(
            &json!({"source_kind": "retail_purchase", "opened": false, "damaged": false})
                .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["may_assert_new"], json!(false));

        let out = engine::condition_guard(
            &json!({"source_kind": "factory_new", "opened": false, "damaged": false}).to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["may_assert_new"], json!(true));
    }
}
