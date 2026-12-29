//! Books W3 print composer core (`books_compose`): deterministic PDF
//! layout composition, PDF preflight inspection, variation-distance
//! computation for the story engine's structural-personalisation rule,
//! and line-art raster statistics feeding the colouring QA queue.
//!
//! The PDF writer is deliberately minimal and fully deterministic:
//! base-14 Helvetica text, a vector scene frame per page, no external
//! assets, no clock, no randomness — the same page spec always yields
//! the same bytes. Preflight inspects page boxes, page count and font
//! presence; it reports raster-image DPI as not-applicable when a PDF
//! carries no raster images (the composer emits none). The art stats
//! function only *flags* line art for the human QA queue; it never
//! passes AI-origin art on its own (DESIGN §8).

use rustler::{Binary, Env, NewBinary, NifResult};
use serde_json::Value;

const MAX_PAGES: usize = 900;
const MAX_TEXT_BYTES: usize = 4_000;

fn escape_pdf_text(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '(' => out.push_str("\\("),
            ')' => out.push_str("\\)"),
            '\\' => out.push_str("\\\\"),
            '/' => out.push_str("\\057"),
            '\n' | '\r' => out.push(' '),
            c if (c as u32) < 0x20 => out.push(' '),
            c => push_winansi(&mut out, c),
        }
    }
    if out.len() > MAX_TEXT_BYTES {
        let mut cut = MAX_TEXT_BYTES;
        while !out.is_char_boundary(cut) {
            cut -= 1;
        }
        out.truncate(cut);
    }
    out
}


/// Emit one character as its WinAnsi codepoint, octal-escaped
/// when it is not plain printable ASCII. Latin-1 letters map to
/// the same byte value (WinAnsi agrees with Latin-1 from 0xA0
/// up); the punctuation block uses the WinAnsi table; anything
/// with no WinAnsi codepoint (non-Latin scripts, emoji) degrades
/// to '?' — base-14 Helvetica cannot render it, and a visible
/// placeholder beats mojibake.
fn push_winansi(out: &mut String, c: char) {
    // Printable ASCII passes through raw (the delimiter specials
    // are handled by the caller's earlier match arms).
    if (' '..='~').contains(&c) {
        out.push(c);
        return;
    }
    let byte: Option<u8> = match c {
        '\u{a0}'..='\u{ff}' => Some(c as u8),
        '\u{20ac}' => Some(0x80),
        '\u{201a}' => Some(0x82),
        '\u{0192}' => Some(0x83),
        '\u{201e}' => Some(0x84),
        '\u{2026}' => Some(0x85),
        '\u{2020}' => Some(0x86),
        '\u{2021}' => Some(0x87),
        '\u{02c6}' => Some(0x88),
        '\u{2030}' => Some(0x89),
        '\u{0160}' => Some(0x8a),
        '\u{2039}' => Some(0x8b),
        '\u{0152}' => Some(0x8c),
        '\u{017d}' => Some(0x8e),
        '\u{2018}' => Some(0x91),
        '\u{2019}' => Some(0x92),
        '\u{201c}' => Some(0x93),
        '\u{201d}' => Some(0x94),
        '\u{2022}' => Some(0x95),
        '\u{2013}' => Some(0x96),
        '\u{2014}' => Some(0x97),
        '\u{02dc}' => Some(0x98),
        '\u{2122}' => Some(0x99),
        '\u{0161}' => Some(0x9a),
        '\u{203a}' => Some(0x9b),
        '\u{0153}' => Some(0x9c),
        '\u{017e}' => Some(0x9e),
        '\u{0178}' => Some(0x9f),
        _ => None,
    };
    match byte {
        Some(b) => out.push_str(&format!("\\{:03o}", b)),
        None => out.push('?'),
    }
}

fn fnum(v: f64) -> String {
    if v == v.trunc() {
        format!("{}", v as i64)
    } else {
        format!("{:.2}", v)
    }
}

/// Compose a print-ready PDF from a JSON page spec:
/// `{page_w_pt, page_h_pt, bleed_pt, pages: [{scene, texts: [..]}]}`.
/// Page dimensions are the full bleed page size in points. Returns the
/// PDF bytes.
#[rustler::nif(schedule = "DirtyCpu")]
fn compose_pdf<'a>(env: Env<'a>, spec_json: String) -> NifResult<Binary<'a>> {
    let spec: Value = serde_json::from_str(&spec_json)
        .map_err(|e| rustler::Error::Term(Box::new(format!("invalid spec json: {e}"))))?;
    let page_w = spec.get("page_w_pt").and_then(Value::as_f64).unwrap_or(0.0);
    let page_h = spec.get("page_h_pt").and_then(Value::as_f64).unwrap_or(0.0);
    let bleed = spec.get("bleed_pt").and_then(Value::as_f64).unwrap_or(0.0);
    let pages = spec
        .get("pages")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    if page_w <= 0.0 || page_h <= 0.0 || pages.is_empty() || pages.len() > MAX_PAGES {
        return Err(rustler::Error::Term(Box::new(
            "invalid spec: page size and 1..=900 pages required".to_string(),
        )));
    }

    // Object numbering: 1 catalog, 2 pages, 3 font, then per page a
    // page object and a content object.
    let mut objects: Vec<Vec<u8>> = Vec::new();
    let kids: Vec<String> = (0..pages.len()).map(|i| format!("{} 0 R", 4 + i * 2)).collect();
    objects.push(b"<< /Type /Catalog /Pages 2 0 R >>".to_vec());
    objects.push(
        format!(
            "<< /Type /Pages /Kids [{}] /Count {} >>",
            kids.join(" "),
            pages.len()
        )
        .into_bytes(),
    );
    objects.push(
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
            .to_vec(),
    );

    for page in &pages {
        let scene = page.get("scene").and_then(Value::as_str).unwrap_or("");
        let texts: Vec<String> = page
            .get("texts")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        let content_obj = 5 + objects.len() - 3;
        let page_obj = format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {w} {h}] /BleedBox [0 0 {w} {h}] \
             /TrimBox [{b} {b} {tw} {th}] /Resources << /Font << /F1 3 0 R >> >> \
             /Contents {c} 0 R >>",
            w = fnum(page_w),
            h = fnum(page_h),
            b = fnum(bleed),
            tw = fnum(page_w - bleed),
            th = fnum(page_h - bleed),
            c = content_obj
        );
        objects.push(page_obj.into_bytes());

        let mut stream = String::new();
        // Paper.
        stream.push_str(&format!(
            "1 1 1 rg 0 0 {} {} re f\n",
            fnum(page_w),
            fnum(page_h)
        ));
        // Scene frame.
        let inset = bleed + 27.0;
        stream.push_str(&format!(
            "0.25 0.25 0.25 RG 1.2 w {} {} {} {} re S\n",
            fnum(inset),
            fnum(inset),
            fnum(page_w - 2.0 * inset),
            fnum(page_h - 2.0 * inset)
        ));
        if !scene.is_empty() {
            stream.push_str(&format!(
                "BT /F1 9 Tf {} {} Td ({}) Tj ET\n",
                fnum(inset + 6.0),
                fnum(page_h - inset - 14.0),
                escape_pdf_text(scene)
            ));
        }
        // Body text, top-down from below the scene label.
        let mut y = page_h - inset - 44.0;
        for (i, line) in texts.iter().enumerate() {
            let size = if i == 0 { 17.0 } else { 12.5 };
            let leading = if i == 0 { 30.0 } else { 19.0 };
            stream.push_str(&format!(
                "BT /F1 {} Tf {} {} Td ({}) Tj ET\n",
                fnum(size),
                fnum(inset + 10.0),
                fnum(y),
                escape_pdf_text(line)
            ));
            y -= leading;
            if y < inset + 12.0 {
                break;
            }
        }
        let stream_bytes = stream.into_bytes();
        let mut content = format!("<< /Length {} >>\nstream\n", stream_bytes.len()).into_bytes();
        content.extend_from_slice(&stream_bytes);
        content.extend_from_slice(b"\nendstream");
        objects.push(content);
    }

    let mut pdf: Vec<u8> = Vec::new();
    pdf.extend_from_slice(b"%PDF-1.4\n");
    let mut offsets: Vec<usize> = Vec::new();
    for (i, obj) in objects.iter().enumerate() {
        offsets.push(pdf.len());
        pdf.extend_from_slice(format!("{} 0 obj\n", i + 1).as_bytes());
        pdf.extend_from_slice(obj);
        pdf.extend_from_slice(b"\nendobj\n");
    }
    let xref_at = pdf.len();
    pdf.extend_from_slice(format!("xref\n0 {}\n", objects.len() + 1).as_bytes());
    pdf.extend_from_slice(b"0000000000 65535 f \n");
    for off in &offsets {
        pdf.extend_from_slice(format!("{:010} 00000 n \n", off).as_bytes());
    }
    pdf.extend_from_slice(
        format!(
            "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{}\n%%EOF\n",
            objects.len() + 1,
            xref_at
        )
        .as_bytes(),
    );

    let mut out = NewBinary::new(env, pdf.len());
    out.as_mut_slice().copy_from_slice(&pdf);
    Ok(out.into())
}

fn count_occurrences(haystack: &[u8], needle: &[u8]) -> usize {
    if needle.is_empty() || haystack.len() < needle.len() {
        return 0;
    }
    haystack
        .windows(needle.len())
        .filter(|w| *w == needle)
        .count()
}

/// Preflight a PDF against a print profile:
/// `{page_min, page_max, page_w_pt, page_h_pt}` (full bleed size).
/// Returns a JSON verdict string.
#[rustler::nif(schedule = "DirtyCpu")]
fn preflight_pdf(pdf: Binary, profile_json: String) -> NifResult<String> {
    let profile: Value = serde_json::from_str(&profile_json)
        .map_err(|e| rustler::Error::Term(Box::new(format!("invalid profile json: {e}"))))?;
    let page_min = profile.get("page_min").and_then(Value::as_u64).unwrap_or(0) as usize;
    let page_max = profile
        .get("page_max")
        .and_then(Value::as_u64)
        .unwrap_or(usize::MAX as u64) as usize;
    let want_w = profile.get("page_w_pt").and_then(Value::as_f64).unwrap_or(0.0);
    let want_h = profile.get("page_h_pt").and_then(Value::as_f64).unwrap_or(0.0);

    let bytes: &[u8] = pdf.as_slice();
    let mut failures: Vec<String> = Vec::new();
    if !bytes.starts_with(b"%PDF") {
        failures.push("missing_pdf_header".to_string());
    }
    let page_count =
        count_occurrences(bytes, b"/Type /Page") - count_occurrences(bytes, b"/Type /Pages");
    if page_count < page_min {
        failures.push(format!("page_count {page_count} below profile minimum {page_min}"));
    }
    if page_count > page_max {
        failures.push(format!("page_count {page_count} above profile maximum {page_max}"));
    }

    // First MediaBox.
    let text = String::from_utf8_lossy(bytes);
    let (mut box_w, mut box_h) = (0.0f64, 0.0f64);
    if let Some(pos) = text.find("/MediaBox") {
        let nums: Vec<f64> = text[pos..]
            .chars()
            .take(48)
            .collect::<String>()
            .split(|c: char| !(c.is_ascii_digit() || c == '.' || c == '-'))
            .filter_map(|t| t.parse::<f64>().ok())
            .collect();
        if nums.len() >= 4 {
            box_w = (nums[2] - nums[0]).abs();
            box_h = (nums[3] - nums[1]).abs();
        }
    }
    if box_w == 0.0 || (box_w - want_w).abs() > 1.5 || (box_h - want_h).abs() > 1.5 {
        failures.push(format!(
            "mediabox {box_w}x{box_h}pt does not match profile page {want_w}x{want_h}pt"
        ));
    }
    let has_font = text.contains("/BaseFont");
    if !has_font {
        failures.push("no_font_resource".to_string());
    }
    let raster_images = count_occurrences(bytes, b"/Subtype /Image");

    let verdict = serde_json::json!({
        "ok": failures.is_empty(),
        "page_count": page_count,
        "mediabox_pt": [box_w, box_h],
        "font": if has_font { "present_base14_or_embedded" } else { "missing" },
        "raster_images": raster_images,
        "image_dpi": if raster_images == 0 { "not_applicable_no_raster_images" } else { "unchecked" },
        "failures": failures
    });
    Ok(verdict.to_string())
}

/// Jaccard distance over two JSON arrays of page-sequence tokens:
/// 0.0 = identical token sets, 1.0 = disjoint. The story engine's
/// structural-personalisation measure (DESIGN §2.2).
#[rustler::nif(schedule = "DirtyCpu")]
fn variation_distance(a_json: String, b_json: String) -> NifResult<f64> {
    let parse = |s: &str| -> NifResult<std::collections::BTreeSet<String>> {
        let v: Value = serde_json::from_str(s)
            .map_err(|e| rustler::Error::Term(Box::new(format!("invalid tokens json: {e}"))))?;
        Ok(v.as_array()
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default())
    };
    let a = parse(&a_json)?;
    let b = parse(&b_json)?;
    let union = a.union(&b).count();
    if union == 0 {
        return Ok(0.0);
    }
    let inter = a.intersection(&b).count();
    Ok(1.0 - (inter as f64) / (union as f64))
}

/// Line-art raster statistics for the colouring QA queue: mean,
/// variance and dark-pixel ratio over a grayscale raster. Flags
/// only — the human QA pass decides (DESIGN §8).
#[rustler::nif(schedule = "DirtyCpu")]
fn art_stats(raster: Binary) -> NifResult<String> {
    let bytes: &[u8] = raster.as_slice();
    if bytes.is_empty() {
        return Err(rustler::Error::Term(Box::new("empty raster".to_string())));
    }
    let n = bytes.len() as f64;
    let mean = bytes.iter().map(|&b| b as f64).sum::<f64>() / n;
    let var = bytes.iter().map(|&b| (b as f64 - mean).powi(2)).sum::<f64>() / n;
    let dark = bytes.iter().filter(|&&b| b < 128).count() as f64 / n;
    let verdict = serde_json::json!({
        "pixels": bytes.len(),
        "mean": mean,
        "variance": var,
        "dark_ratio": dark,
        "grey_wash_suspect": mean > 200.0 && dark > 0.02 && dark < 0.35,
        "verdict": "flagged_for_human_qa"
    });
    Ok(verdict.to_string())
}

rustler::init!("Elixir.CosmoHost.Books.Native");

#[cfg(test)]
mod tests {
    use super::*;

    fn spec(pages: usize) -> String {
        let pages_json: Vec<String> = (0..pages)
            .map(|i| format!("{{\"scene\": \"scene-{i}\", \"texts\": [\"Title {i}\", \"body line\"]}}"))
            .collect();
        format!(
            "{{\"page_w_pt\": 630.0, \"page_h_pt\": 630.0, \"bleed_pt\": 9.0, \"pages\": [{}]}}",
            pages_json.join(",")
        )
    }

    #[test]
    fn distance_bounds() {
        // Pure-helper behaviour mirrored from variation_distance's set math.
        let a: std::collections::BTreeSet<String> =
            ["x".to_string(), "y".to_string()].into_iter().collect();
        let b: std::collections::BTreeSet<String> =
            ["y".to_string(), "z".to_string()].into_iter().collect();
        let union = a.union(&b).count();
        let inter = a.intersection(&b).count();
        assert_eq!(union, 3);
        assert_eq!(inter, 1);
    }

    #[test]
    fn long_multibyte_text_truncates_on_a_char_boundary() {
        // 3-byte characters straddling the 4000-byte cap: the escape
        // must not panic and must stay valid UTF-8.
        let text = "\u{20ac}".repeat(2000);
        let out = escape_pdf_text(&text);
        assert!(out.len() <= MAX_TEXT_BYTES);
        assert!(std::str::from_utf8(out.as_bytes()).is_ok());
    }

    #[test]
    fn user_text_cannot_forge_page_objects() {
        // A dedication containing "/Type /Page" must not be able to
        // inflate the preflight page count: '/' is octal-escaped in
        // text strings, so the literal bytes never appear.
        let out = escape_pdf_text("/Type /Page /Type /Page");
        assert!(!out.contains("/Type"));
        assert_eq!(out, "\\057Type \\057Page \\057Type \\057Page");
    }

    #[test]
    fn page_counting_excludes_pages_node() {
        let pdf = b"/Type /Pages /Type /Page /Type /Page".to_vec();
        assert_eq!(
            count_occurrences(&pdf, b"/Type /Page") - count_occurrences(&pdf, b"/Type /Pages"),
            2
        );
    }

    #[test]
    fn non_ascii_text_is_transcoded_to_winansi() {
        // e-acute is WinAnsi 0xE9 (octal 351); the em dash is
        // WinAnsi 0x97 (octal 227). Raw UTF-8 bytes would render
        // as mojibake under the declared encoding.
        let out = escape_pdf_text("Caf\u{e9} \u{2014} Ava");
        assert_eq!(out, "Caf\\351 \\227 Ava");
        // A character with no WinAnsi codepoint degrades to '?'.
        assert_eq!(escape_pdf_text("a\u{732}b"), "a?b");
    }

    #[test]
    fn escape_handles_parens() {
        assert_eq!(escape_pdf_text("a(b)c\\d"), "a\\(b\\)c\\\\d");
    }
}
