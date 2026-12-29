//! `storefront_match` — UPC/EAN→ASIN match scoring, spreadsheet-row
//! normalisation, MOQ-reality arithmetic and chargeable-weight maths
//! (DESIGN §5). Pure functions; the SP-API calls that feed it live in
//! the Elixir connection, never here.
//!
//! Match policy (crate policy, recorded in every score record):
//! an exact EAN/UPC match (check-digit valid) scores 1.0. Otherwise
//! the score is 0.6 × title similarity + 0.4 × image similarity
//! (1 − hamming/64) when an image hash is supplied, or title
//! similarity alone when it is not. Verdicts: `match` ≥ 0.85,
//! `review` ≥ 0.60, otherwise `no_match`. A human confirms every
//! `review`; nothing in this crate approves a product.

use serde_json::{json, Value};

mod engine {
    use serde_json::{json, Value};

    /// Normalise a title for comparison: lowercase, punctuation to
    /// spaces, collapsed whitespace, token set semantics applied by
    /// the similarity function.
    pub fn normalise_title(title: &str) -> String {
        let mut out = String::with_capacity(title.len());
        let mut last_space = true;
        for ch in title.chars() {
            if ch.is_alphanumeric() {
                out.extend(ch.to_lowercase());
                last_space = false;
            } else if !last_space {
                out.push(' ');
                last_space = true;
            }
        }
        out.trim().to_string()
    }

    fn token_set(title: &str) -> Vec<String> {
        let mut tokens: Vec<String> = normalise_title(title)
            .split(' ')
            .filter(|t| !t.is_empty())
            .map(|t| t.to_string())
            .collect();
        tokens.sort();
        tokens.dedup();
        tokens
    }

    /// Title similarity in [0, 1]: the mean of token-set Jaccard and
    /// containment (shared ÷ smaller set), so a short exact title
    /// inside a longer keyword-stuffed one still scores high.
    pub fn title_similarity(a: &str, b: &str) -> f64 {
        let ta = token_set(a);
        let tb = token_set(b);
        if ta.is_empty() || tb.is_empty() {
            return 0.0;
        }
        let shared = ta.iter().filter(|t| tb.contains(t)).count() as f64;
        let union = (ta.len() + tb.len()) as f64 - shared;
        let jaccard = shared / union;
        let containment = shared / ta.len().min(tb.len()) as f64;
        (jaccard + containment) / 2.0
    }

    /// 8×8 average hash over the raw bytes, read as a grayscale grid
    /// in row-major order: each of the 64 cells averages its byte
    /// block; a bit is 1 when the cell mean is at or above the global
    /// mean. Deterministic over identical bytes; near-duplicate
    /// images land at small Hamming distances. This is a byte-grid
    /// hash, not a decoded-image hash — it ranks candidates for the
    /// Catalog match, it does not identify images.
    pub fn image_phash(bytes: &[u8]) -> u64 {
        if bytes.is_empty() {
            return 0;
        }
        let mut cells = [0f64; 64];
        for (i, byte) in bytes.iter().enumerate() {
            let cell = (i * 64) / bytes.len().max(1);
            cells[cell.min(63)] += *byte as f64;
        }
        let counts = {
            let mut c = [0f64; 64];
            for i in 0..bytes.len() {
                c[((i * 64) / bytes.len().max(1)).min(63)] += 1.0;
            }
            c
        };
        let mut means = [0f64; 64];
        let mut total = 0f64;
        for i in 0..64 {
            means[i] = if counts[i] > 0.0 {
                cells[i] / counts[i]
            } else {
                0.0
            };
            total += means[i];
        }
        let mean = total / 64.0;
        let mut hash: u64 = 0;
        for (i, m) in means.iter().enumerate() {
            if *m >= mean {
                hash |= 1 << i;
            }
        }
        hash
    }

    pub fn hamming(a: u64, b: u64) -> u32 {
        (a ^ b).count_ones()
    }

    /// EAN-13 / UPC-A check-digit validation. Returns the code kind
    /// when the digits are well-formed and the check digit verifies.
    pub fn validate_code(raw: &str) -> Option<&'static str> {
        let digits: Vec<u32> = raw.chars().filter_map(|c| c.to_digit(10)).collect();
        if digits.len() != raw.chars().filter(|c| !c.is_whitespace()).count() {
            // Non-digit content beyond spaces: not a bare code.
            if raw.chars().any(|c| c.is_alphabetic()) {
                return None;
            }
        }
        match digits.len() {
            13 => {
                let sum: u32 = digits[..12]
                    .iter()
                    .enumerate()
                    .map(|(i, d)| d * if i % 2 == 0 { 1 } else { 3 })
                    .sum();
                if (10 - sum % 10) % 10 == digits[12] {
                    Some("ean13")
                } else {
                    None
                }
            }
            12 => {
                let sum: u32 = digits[..11]
                    .iter()
                    .enumerate()
                    .map(|(i, d)| d * if i % 2 == 0 { 3 } else { 1 })
                    .sum();
                if (10 - sum % 10) % 10 == digits[11] {
                    Some("upca")
                } else {
                    None
                }
            }
            _ => None,
        }
    }

    fn field<'a>(v: &'a Value, key: &str, path: &str) -> Result<&'a Value, String> {
        v.get(key)
            .ok_or_else(|| format!("missing required input: {path}.{key}"))
    }

    /// Normalise one spreadsheet row (DESIGN §1.1 lane (c)): trims and
    /// case-folds text fields, extracts and validates the product
    /// code, and reports what could not be normalised instead of
    /// silently passing it through.
    pub fn normalise_row(request_json: &str) -> Result<String, String> {
        let req: Value = serde_json::from_str(request_json)
            .map_err(|e| format!("request is not valid JSON: {e}"))?;
        let code_raw = field(&req, "upc_ean", "row")?
            .as_str()
            .ok_or("invalid input: row.upc_ean (string expected)")?;
        let digits: String = code_raw.chars().filter(|c| c.is_ascii_digit()).collect();
        let code_kind = validate_code(code_raw);
        let title = req
            .get("title")
            .and_then(|t| t.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        Ok(json!({
            "upc_ean": digits,
            "code_kind": code_kind,
            "code_valid": code_kind.is_some(),
            "title": title,
            "title_normalised": normalise_title(&title),
            "supplier_sku": req.get("supplier_sku").and_then(|v| v.as_str()).unwrap_or("").trim(),
            "issues": if code_kind.is_none() { vec!["upc_ean fails check-digit validation"] } else { vec![] }
        })
        .to_string())
    }

    /// Score one candidate↔catalogue match. See the crate docs for
    /// the policy and thresholds.
    pub fn match_score(request_json: &str) -> Result<String, String> {
        let req: Value = serde_json::from_str(request_json)
            .map_err(|e| format!("request is not valid JSON: {e}"))?;
        let cand_code = field(&req, "candidate_upc_ean", "match")?
            .as_str()
            .ok_or("invalid input: match.candidate_upc_ean (string expected)")?;
        let cat_code = field(&req, "catalog_upc_ean", "match")?
            .as_str()
            .ok_or("invalid input: match.catalog_upc_ean (string expected)")?;
        let cand_digits: String = cand_code.chars().filter(|c| c.is_ascii_digit()).collect();
        let cat_digits: String = cat_code.chars().filter(|c| c.is_ascii_digit()).collect();
        let ean_exact = !cand_digits.is_empty()
            && cand_digits == cat_digits
            && validate_code(cand_code).is_some();

        let title_sim = match (
            req.get("candidate_title").and_then(|t| t.as_str()),
            req.get("catalog_title").and_then(|t| t.as_str()),
        ) {
            (Some(a), Some(b)) => title_similarity(a, b),
            _ => 0.0,
        };

        let image_sim = match (
            req.get("candidate_phash").and_then(|v| v.as_u64()),
            req.get("catalog_phash").and_then(|v| v.as_u64()),
        ) {
            (Some(a), Some(b)) => Some(1.0 - hamming(a, b) as f64 / 64.0),
            _ => None,
        };

        let (score, basis) = if ean_exact {
            (1.0, "ean_exact")
        } else if let Some(img) = image_sim {
            (0.6 * title_sim + 0.4 * img, "title+image")
        } else {
            (title_sim, "title_only")
        };
        let verdict = if score >= 0.85 {
            "match"
        } else if score >= 0.60 {
            "review"
        } else {
            "no_match"
        };
        Ok(json!({
            "score": (score * 10_000.0).round() / 10_000.0,
            "verdict": verdict,
            "basis": basis,
            "ean_exact": ean_exact,
            "title_similarity": (title_sim * 10_000.0).round() / 10_000.0,
            "image_similarity": image_sim.map(|s| (s * 10_000.0).round() / 10_000.0),
            "policy": "ean exact = 1.0; else 0.6*title + 0.4*image (title alone without an image); match >= 0.85, review >= 0.60"
        })
        .to_string())
    }

    /// MOQ-reality arithmetic (DESIGN §1.1): a headline MOQ multiplies
    /// per colour/size variant — the effective MOQ is the greater of
    /// the headline and per-variant MOQ × variants, and the
    /// multiplication is flagged, never hidden.
    pub fn moq_reality(request_json: &str) -> Result<String, String> {
        let req: Value = serde_json::from_str(request_json)
            .map_err(|e| format!("request is not valid JSON: {e}"))?;
        let gi = |key: &str| -> Result<i64, String> {
            field(&req, key, "moq")?
                .as_i64()
                .ok_or_else(|| format!("invalid input: moq.{key} (integer expected)"))
        };
        let base = gi("base_moq")?;
        let per_variant = gi("per_variant_moq")?;
        let colours = gi("colours")?;
        let sizes = gi("sizes")?;
        let variants = (colours.max(1)) * (sizes.max(1));
        let multiplied = per_variant * variants;
        let effective = base.max(multiplied);
        Ok(json!({
            "base_moq": base,
            "variants": variants,
            "multiplied_moq": multiplied,
            "effective_moq": effective,
            "multiplication_flag": multiplied > base,
            "unit_price_cents": req.get("unit_price_cents").and_then(|v| v.as_i64()),
            "effective_order_value_cents": req.get("unit_price_cents").and_then(|v| v.as_i64()).map(|p| p * effective)
        })
        .to_string())
    }

    /// Chargeable weight (DESIGN §2.1 F2): max(actual, volumetric);
    /// air divides L×W×H by 6,000, courier by 5,000 (cm³ → kg).
    pub fn chargeable_weight(request_json: &str) -> Result<String, String> {
        let req: Value = serde_json::from_str(request_json)
            .map_err(|e| format!("request is not valid JSON: {e}"))?;
        let actual_g = field(&req, "weight_grams", "weight")?
            .as_i64()
            .ok_or("invalid input: weight.weight_grams (integer expected)")?;
        if actual_g <= 0 {
            return Err("invalid input: weight.weight_grams (positive integer expected)".into());
        }
        let mode = field(&req, "mode", "weight")?
            .as_str()
            .ok_or("invalid input: weight.mode (string expected)")?;
        let volumetric_g = match req.get("dims_cm") {
            Some(Value::Array(dims)) if dims.len() == 3 => {
                // Validated like the margin engine: a non-integer
                // entry is an error, never a silently smaller box.
                let mut vol: i64 = 1;
                for d in dims {
                    match d.as_i64() {
                        Some(v) if v > 0 => vol *= v,
                        _ => {
                            return Err("invalid input: weight.dims_cm (array of 3 positive integers expected)".into())
                        }
                    }
                }
                match mode {
                    "air" => Some(vol / 6),
                    "courier" => Some(vol / 5),
                    _ => None,
                }
            }
            _ => None,
        };
        let chargeable = match volumetric_g {
            Some(v) => actual_g.max(v),
            None => actual_g,
        };
        Ok(json!({
            "actual_grams": actual_g,
            "volumetric_grams": volumetric_g,
            "chargeable_grams": chargeable,
            "chargeable_kg_milli": chargeable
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

/// Normalise one spreadsheet row (JSON in/out).
#[rustler::nif]
fn normalise_row(request_json: String) -> String {
    wrap(engine::normalise_row, request_json)
}

/// Score a candidate↔catalogue match (JSON in/out).
#[rustler::nif]
fn match_score(request_json: String) -> String {
    wrap(engine::match_score, request_json)
}

/// MOQ-reality arithmetic (JSON in/out).
#[rustler::nif]
fn moq_reality(request_json: String) -> String {
    wrap(engine::moq_reality, request_json)
}

/// Chargeable-weight maths (JSON in/out).
#[rustler::nif]
fn chargeable_weight(request_json: String) -> String {
    wrap(engine::chargeable_weight, request_json)
}

/// Title similarity in [0, 1] (see the crate docs).
#[rustler::nif]
fn title_similarity(a: String, b: String) -> f64 {
    engine::title_similarity(&a, &b)
}

/// 8×8 byte-grid average hash of image bytes.
#[rustler::nif]
fn image_phash(data: rustler::Binary) -> u64 {
    engine::image_phash(data.as_slice())
}

/// Hamming distance between two hashes.
#[rustler::nif]
fn hamming(a: u64, b: u64) -> u32 {
    engine::hamming(a, b)
}

rustler::init!(
    "Elixir.CosmoHost.Storefront.Native.Match",
    [
        normalise_row,
        match_score,
        moq_reality,
        chargeable_weight,
        title_similarity,
        image_phash,
        hamming
    ]
);

#[cfg(test)]
mod tests {
    use super::engine;
    use serde_json::json;

    #[test]
    fn ean13_check_digit() {
        // 5901234123457 is the canonical valid EAN-13 example.
        assert_eq!(engine::validate_code("5901234123457"), Some("ean13"));
        assert_eq!(engine::validate_code("5901234123458"), None);
        // UPC-A canonical example 036000241457.
        assert_eq!(engine::validate_code("036000241457"), Some("upca"));
        assert_eq!(engine::validate_code("123"), None);
    }

    #[test]
    fn title_similarity_rewards_shared_tokens() {
        let same = engine::title_similarity(
            "Stainless Steel Drink Bottle 750ml",
            "stainless steel drink bottle 750ml",
        );
        assert!((same - 1.0).abs() < 1e-9);
        let partial = engine::title_similarity(
            "Stainless Steel Drink Bottle 750ml",
            "Insulated Steel Bottle 1L Black",
        );
        assert!(partial > 0.2 && partial < 0.8, "partial = {partial}");
        assert_eq!(engine::title_similarity("abc", "xyz"), 0.0);
    }

    #[test]
    fn phash_identical_and_distinct() {
        let data: Vec<u8> = (0..4096).map(|i| (i % 251) as u8).collect();
        let h1 = engine::image_phash(&data);
        assert_eq!(h1, engine::image_phash(&data.clone()));
        let other: Vec<u8> = (0..4096).map(|i| (255 - (i % 251)) as u8).collect();
        assert!(engine::hamming(h1, engine::image_phash(&other)) > 10);
        assert_eq!(engine::image_phash(&[]), 0);
    }

    #[test]
    fn match_score_ean_exact_wins() {
        let out = engine::match_score(
            &json!({
                "candidate_upc_ean": "5901234123457",
                "catalog_upc_ean": "5901234123457",
                "candidate_title": "anything",
                "catalog_title": "something else entirely"
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["verdict"], json!("match"));
        assert_eq!(v["basis"], json!("ean_exact"));
    }

    #[test]
    fn moq_multiplication_is_flagged() {
        let out = engine::moq_reality(
            &json!({"base_moq": 100, "per_variant_moq": 50, "colours": 4, "sizes": 3, "unit_price_cents": 250})
                .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["effective_moq"], json!(600));
        assert_eq!(v["multiplication_flag"], json!(true));
        assert_eq!(v["effective_order_value_cents"], json!(150_000));
    }

    #[test]
    #[test]
    fn chargeable_weight_rejects_non_integer_dims() {
        // F-54/F-68: same discipline as the margin engine — a
        // string dim is an error, not a silently smaller box.
        let err = engine::chargeable_weight(
            &json!({"weight_grams": 400, "mode": "air", "dims_cm": ["30", 20, 10]}).to_string(),
        )
        .unwrap_err();
        assert!(err.contains("dims_cm"), "{err}");
    }

    #[test]
    fn chargeable_weight_takes_the_greater() {
        let out = engine::chargeable_weight(
            &json!({"weight_grams": 400, "mode": "air", "dims_cm": [30, 20, 10]}).to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        // 30*20*10 / 6 = 1000 g volumetric > 400 g actual.
        assert_eq!(v["chargeable_grams"], json!(1000));
    }
}
