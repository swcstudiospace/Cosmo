//! `storefront_tags` — facet algebra over tag sets (DESIGN §9):
//! tag-set matching for facet queries, bundle-pair candidate
//! generation from `complementary_pair` relations, and
//! variation-gap detection over family structures.
//!
//! The vocabulary itself is owned by the ledger
//! (`storefront_tag_vocabulary`); this crate never invents a tag —
//! it computes over assignments it is given. Parameterised tags
//! (`complementary_pair:<listing_id>`, `variation_gap:<theme>:<value>`)
//! are single strings here, exactly as recorded.

use serde_json::{json, Value};

mod engine {
    use serde_json::{json, Value};
    use std::collections::BTreeMap;

    fn parse(s: &str) -> Result<Value, String> {
        serde_json::from_str(s).map_err(|e| format!("request is not valid JSON: {e}"))
    }

    /// subject → set of "facet:tag" strings, from assignment records.
    fn subject_tags(req: &Value) -> Result<BTreeMap<String, Vec<String>>, String> {
        let assignments = req
            .get("assignments")
            .and_then(|v| v.as_array())
            .ok_or("missing required input: assignments (array expected)")?;
        let mut map: BTreeMap<String, Vec<String>> = BTreeMap::new();
        for a in assignments {
            let subject = a.get("subject").and_then(|v| v.as_str()).unwrap_or("");
            let facet = a.get("facet").and_then(|v| v.as_str()).unwrap_or("");
            let tag = a.get("tag").and_then(|v| v.as_str()).unwrap_or("");
            if subject.is_empty() || facet.is_empty() || tag.is_empty() {
                continue;
            }
            map.entry(subject.to_string())
                .or_default()
                .push(format!("{facet}:{tag}"));
        }
        for tags in map.values_mut() {
            tags.sort();
            tags.dedup();
        }
        Ok(map)
    }

    fn str_list(v: Option<&Value>) -> Vec<String> {
        v.and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|t| t.as_str().map(|s| s.to_string()))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Facet query: subjects carrying every `all` tag, at least one
    /// `any` tag (when given), and no `none` tag. Query tags are
    /// "facet:tag" strings — the same shape the planner consumes
    /// (DESIGN §9: S&S set = replenishable ∧ sns_eligible ∧
    /// ¬receipt_only_stock).
    pub fn facet_match(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let map = subject_tags(&req)?;
        let query = req.get("query").cloned().unwrap_or_else(|| json!({}));
        let all = str_list(query.get("all"));
        let any = str_list(query.get("any"));
        let none = str_list(query.get("none"));
        let mut subjects: Vec<String> = vec![];
        for (subject, tags) in &map {
            if !all.iter().all(|t| tags.contains(t)) {
                continue;
            }
            if !any.is_empty() && !any.iter().any(|t| tags.contains(t)) {
                continue;
            }
            if none.iter().any(|t| tags.contains(t)) {
                continue;
            }
            subjects.push(subject.clone());
        }
        Ok(json!({"subjects": subjects, "count": subjects.len()}).to_string())
    }

    /// Bundle-pair candidate generation: a pair exists where a
    /// `bundle_anchor` subject carries `complementary_pair:<other>`
    /// and the other subject is itself tagged `bundle_anchor` or
    /// `bundle_addon` and not `bundle_ineligible` (DESIGN §9/§10).
    pub fn bundle_pairs(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let map = subject_tags(&req)?;
        let mut pairs: Vec<Value> = vec![];
        for (subject, tags) in &map {
            if !tags.iter().any(|t| t == "bundle_role:bundle_anchor") {
                continue;
            }
            // An ineligible anchor forms no pairs at all — the
            // eligibility check applies to BOTH sides of the pair.
            if tags.iter().any(|t| t == "bundle_role:bundle_ineligible") {
                continue;
            }
            for tag in tags {
                if let Some(other) = tag.strip_prefix("bundle_role:complementary_pair:") {
                    // A listing never pairs with itself.
                    if other == subject.as_str() {
                        continue;
                    }
                    let Some(other_tags) = map.get(other) else {
                        continue;
                    };
                    let eligible = (other_tags.iter().any(|t| t == "bundle_role:bundle_anchor")
                        || other_tags.iter().any(|t| t == "bundle_role:bundle_addon"))
                        && !other_tags.iter().any(|t| t == "bundle_role:bundle_ineligible");
                    if eligible {
                        let (a, b) = if subject.as_str() < other {
                            (subject.clone(), other.to_string())
                        } else {
                            (other.to_string(), subject.clone())
                        };
                        pairs.push(json!({"a": a, "b": b}));
                    }
                }
            }
        }
        pairs.sort_by(|x, y| x.to_string().cmp(&y.to_string()));
        pairs.dedup();
        Ok(json!({"pairs": pairs, "count": pairs.len()}).to_string())
    }

    /// Variation-gap detection: given a family's theme and the
    /// values the market expects, the values with no child are the
    /// gaps — each one a sourcing brief (DESIGN §9).
    pub fn variation_gaps(request_json: &str) -> Result<String, String> {
        let req = parse(request_json)?;
        let theme = req
            .get("theme")
            .and_then(|v| v.as_str())
            .ok_or("missing required input: variation_gaps.theme")?;
        let expected = str_list(req.get("expected_values"));
        let present = str_list(req.get("present_values"));
        let gaps: Vec<String> = expected
            .iter()
            .filter(|v| !present.contains(v))
            .map(|v| format!("variation_gap:{theme}:{v}"))
            .collect();
        Ok(json!({"gaps": gaps, "count": gaps.len()}).to_string())
    }

    /// The v1 vocabulary as data (DESIGN §9) — the Elixir Tags
    /// context seeds `storefront_tag_vocabulary` from this and
    /// refuses anything not in it. Parameterised tags are listed by
    /// their prefix.
    pub fn vocabulary() -> Value {
        json!({
            "vocab_version": "storefront-tags/1.0.0",
            "facets": {
                "replenishment": ["replenishable", "consumable", "durable", "seasonal"],
                "bundle_role": ["bundle_anchor", "bundle_addon", "complementary_pair:", "bundle_ineligible"],
                "family": ["variation_parent", "variation_child", "variation_gap:", "standalone"],
                "offer": ["sns_eligible", "sns_funded_5", "sns_funded_10", "coupon_candidate", "deal_candidate", "btp_candidate"],
                "risk": ["receipt_only_stock", "gate_adjacent", "aged_stock_watch", "fx_sensitive"],
                "channel": ["fba", "fbm", "global_store_competing"]
            }
        })
    }
}

fn wrap(f: fn(&str) -> Result<String, String>, request_json: String) -> String {
    match f(&request_json) {
        Ok(out) => out,
        Err(e) => json!({ "error": e }).to_string(),
    }
}

/// Facet-algebra match over assignment records (JSON in/out).
#[rustler::nif]
fn facet_match(request_json: String) -> String {
    wrap(engine::facet_match, request_json)
}

/// Bundle-pair candidate generation (JSON in/out).
#[rustler::nif]
fn bundle_pairs(request_json: String) -> String {
    wrap(engine::bundle_pairs, request_json)
}

/// Variation-gap detection (JSON in/out).
#[rustler::nif]
fn variation_gaps(request_json: String) -> String {
    wrap(engine::variation_gaps, request_json)
}

/// The v1 tag vocabulary as JSON data.
#[rustler::nif]
fn vocabulary() -> String {
    engine::vocabulary().to_string()
}

rustler::init!(
    "Elixir.CosmoHost.Storefront.Native.Tags",
    [facet_match, bundle_pairs, variation_gaps, vocabulary]
);

#[cfg(test)]
mod tests {
    use super::engine;
    use serde_json::json;

    fn assignments() -> serde_json::Value {
        json!({"assignments": [
            {"subject": "lst-1", "facet": "replenishment", "tag": "replenishable"},
            {"subject": "lst-1", "facet": "offer", "tag": "sns_eligible"},
            {"subject": "lst-1", "facet": "channel", "tag": "fba"},
            {"subject": "lst-2", "facet": "replenishment", "tag": "replenishable"},
            {"subject": "lst-2", "facet": "offer", "tag": "sns_eligible"},
            {"subject": "lst-2", "facet": "risk", "tag": "receipt_only_stock"},
            {"subject": "lst-3", "facet": "bundle_role", "tag": "bundle_anchor"},
            {"subject": "lst-3", "facet": "bundle_role", "tag": "complementary_pair:lst-4"},
            {"subject": "lst-4", "facet": "bundle_role", "tag": "bundle_addon"}
        ]})
    }

    #[test]
    fn sns_set_excludes_receipt_only_stock() {
        let mut req = assignments();
        req["query"] = json!({
            "all": ["replenishment:replenishable", "offer:sns_eligible"],
            "none": ["risk:receipt_only_stock"]
        });
        let out = engine::facet_match(&req.to_string()).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["subjects"], json!(["lst-1"]));
    }

    #[test]
    fn bundle_pairs_follow_the_relation() {
        let out = engine::bundle_pairs(&assignments().to_string()).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["pairs"], json!([{"a": "lst-3", "b": "lst-4"}]));
    }

    #[test]
    fn bundle_pairs_respect_anchor_ineligibility_and_self_pairs() {
        // F-56/F-69/F-79: an ineligible ANCHOR forms no pairs, and
        // a listing never pairs with itself.
        let req = json!({"assignments": [
            {"subject": "lst-a", "facet": "bundle_role", "tag": "bundle_anchor"},
            {"subject": "lst-a", "facet": "bundle_role", "tag": "bundle_ineligible"},
            {"subject": "lst-a", "facet": "bundle_role", "tag": "complementary_pair:lst-b"},
            {"subject": "lst-b", "facet": "bundle_role", "tag": "bundle_addon"},
            {"subject": "lst-c", "facet": "bundle_role", "tag": "bundle_anchor"},
            {"subject": "lst-c", "facet": "bundle_role", "tag": "complementary_pair:lst-c"}
        ]});
        let out = engine::bundle_pairs(&req.to_string()).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["pairs"], json!([]), "pairs output: {v}");
    }

    #[test]
    fn variation_gaps_name_missing_values() {
        let out = engine::variation_gaps(
            &json!({"theme": "size", "expected_values": ["S", "M", "L"], "present_values": ["S", "L"]})
                .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["gaps"], json!(["variation_gap:size:M"]));
    }
}
