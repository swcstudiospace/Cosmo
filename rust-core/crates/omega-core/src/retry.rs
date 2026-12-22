//! R3 resilience — retry machinery (port matrix E-2 + PA-6).
//!
//! E-2 is a direct port of Evot's `evotengine` retry module
//! (`src/engine/src/retry.rs`, owner ruling 2026-12-23 lifting C1 for
//! this programme): the [`RetryPolicy`] backoff shape and the
//! `should_retry` classification, including the context-overflow
//! phrase tables from Evot's `provider/error.rs` and the legacy
//! keyword fallback for bare API errors. PA-6 contributes prime-agent
//! `pa-ai`'s `Retry-After` parsing family (`stream_failure/http_retry.rs`):
//! the ms header, the seconds form, and the HTTP-date form with its
//! civil-date math.
//!
//! One deliberate divergence: Evot draws jitter from `rand`; here the
//! jitter sample is an explicit input (`sample` in `[0, 1)`), so the
//! Rust core and the Python fallback compute byte-identical delays
//! for the same inputs — the conformance contract outranks the RNG.

/// Evot's internal backoff constants (intentionally not configurable,
/// as in the source).
pub const INITIAL_DELAY_MS: f64 = 2000.0;
pub const BACKOFF_MULTIPLIER: f64 = 2.0;
pub const MAX_DELAY_MS: f64 = 30_000.0;

/// Retry policy with exponential backoff (Evot `RetryPolicy`).
/// `max_retries == 0` is the disabled, fail-fast policy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RetryPolicy {
    max_retries: usize,
}

impl Default for RetryPolicy {
    fn default() -> Self {
        RetryPolicy { max_retries: 10 }
    }
}

impl RetryPolicy {
    pub fn disabled() -> RetryPolicy {
        RetryPolicy { max_retries: 0 }
    }

    pub fn new(max_retries: usize) -> RetryPolicy {
        RetryPolicy { max_retries }
    }

    pub fn max_retries(&self) -> usize {
        self.max_retries
    }

    /// Delay in milliseconds for a 1-indexed attempt: exponential
    /// backoff capped at [`MAX_DELAY_MS`], jittered ±20% by `sample`
    /// (Evot: `0.8 + rand * 0.4`; here the sample is supplied).
    pub fn delay_for_attempt(&self, attempt: usize, sample: f64) -> u64 {
        let exponent = attempt.saturating_sub(1).min(i32::MAX as usize) as i32;
        let base_ms = INITIAL_DELAY_MS * BACKOFF_MULTIPLIER.powi(exponent);
        let capped_ms = base_ms.min(MAX_DELAY_MS);
        let sample = sample.clamp(0.0, 1.0);
        let jitter = 0.8 + sample * 0.4;
        (capped_ms * jitter) as u64
    }

    /// The full delay schedule for attempts `1..=n`.
    pub fn schedule(&self, samples: &[f64]) -> Vec<u64> {
        samples
            .iter()
            .enumerate()
            .map(|(i, s)| self.delay_for_attempt(i + 1, *s))
            .collect()
    }
}

/// Semantic error classes, mirroring Evot's `ProviderError` variants
/// as wire strings (the binding speaks strings, not Rust enums).
pub mod error_class {
    pub const TRANSIENT: &str = "transient";
    pub const QUOTA_LIMITED: &str = "quota_limited";
    pub const RATE_LIMITED: &str = "rate_limited";
    pub const OVERLOADED: &str = "overloaded";
    pub const AUTH: &str = "auth";
    pub const CONTEXT_OVERFLOW: &str = "context_overflow";
    pub const MODEL_NOT_FOUND: &str = "model_not_found";
    pub const INVALID_REQUEST: &str = "invalid_request";
    pub const CANCELLED: &str = "cancelled";
    pub const API: &str = "api";
    pub const OTHER: &str = "other";
}

const NON_OVERFLOW_PHRASES: [&str; 3] = ["rate limit", "too many requests", "throttl"];

const OVERFLOW_PHRASES: [&str; 31] = [
    "context overflow",
    "prompt is too long",
    "request_too_large",
    "request too large",
    "request exceeds the maximum size",
    "input is too long",
    "exceeds the context window",
    "maximum context length",
    "exceeds the maximum number of tokens allowed",
    "input token count",
    "maximum prompt length",
    "reduce the length of the messages",
    "exceeds the maximum allowed input length",
    "is longer than the model's context length",
    "exceeds the limit of",
    "prompt token count of",
    "exceeds the available context size",
    "greater than the context length",
    "context window exceeds limit",
    "context window exceeded",
    "exceeded model token limit",
    "too large for model with",
    "model_context_window_exceeded",
    "prompt too long",
    "prompt exceeds max length",
    "range of input length should be",
    "but the configured context size is",
    "context length exceeded",
    "context_length_exceeded",
    "too many tokens",
    "token limit exceeded",
];

/// Evot `is_context_overflow_message`: overflow phrases, vetoed by
/// generic rate-limit phrasing.
pub fn is_context_overflow_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    if NON_OVERFLOW_PHRASES.iter().any(|p| lower.contains(p)) {
        return false;
    }
    OVERFLOW_PHRASES.iter().any(|p| lower.contains(p))
}

/// Evot `is_context_overflow`: HTTP 413 is the protocol-level signal;
/// an empty HTTP 400 body counts too.
pub fn is_context_overflow(status: Option<u16>, message: &str) -> bool {
    if status == Some(413) {
        return true;
    }
    if status == Some(400) && message.trim().is_empty() {
        return true;
    }
    is_context_overflow_message(message)
}

/// Classify a provider failure into the semantic classes above
/// (bounded port of Evot `ProviderError::classify`): overflow first,
/// then the structured error type, then HTTP status, then text.
pub fn classify_provider_error(
    status: Option<u16>,
    message: &str,
    error_type: Option<&str>,
) -> &'static str {
    if is_context_overflow(status, message) {
        return error_class::CONTEXT_OVERFLOW;
    }
    match error_type {
        Some("rate_limit_error") => return error_class::RATE_LIMITED,
        Some("overloaded_error") => return error_class::OVERLOADED,
        Some("authentication_error") | Some("permission_error") => {
            return error_class::AUTH;
        }
        Some("not_found_error") => return error_class::MODEL_NOT_FOUND,
        Some("invalid_request_error") => return error_class::INVALID_REQUEST,
        _ => {}
    }
    match status {
        Some(429) => error_class::RATE_LIMITED,
        Some(529) => error_class::OVERLOADED,
        Some(401) | Some(403) => error_class::AUTH,
        Some(404) => error_class::MODEL_NOT_FOUND,
        Some(408) => error_class::TRANSIENT,
        Some(s) if (500..600).contains(&s) => error_class::TRANSIENT,
        Some(s) if (400..500).contains(&s) => error_class::INVALID_REQUEST,
        _ => {
            if is_retryable_api_message(message) {
                error_class::TRANSIENT
            } else {
                error_class::OTHER
            }
        }
    }
}

/// Whether this error is safe to retry (Evot `should_retry`):
/// transient and quota-limited classes retry; protocol-declared
/// permanent errors never do; a bare `api` error falls back to
/// keyword matching, with context overflow vetoed first (overflow is
/// handled by compaction, not retry).
pub fn should_retry(error_class: &str, message: &str) -> bool {
    match error_class {
        error_class::TRANSIENT
        | error_class::QUOTA_LIMITED
        | error_class::RATE_LIMITED
        | error_class::OVERLOADED => true,
        error_class::MODEL_NOT_FOUND | error_class::INVALID_REQUEST => false,
        error_class::API => {
            !is_context_overflow_message(message) && is_retryable_api_message(message)
        }
        _ => false,
    }
}

/// Evot's legacy keyword fallback for bare API errors.
pub fn is_retryable_api_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    lower.contains("rate limit")
        || lower.contains("overloaded")
        || lower.contains("try again")
        || lower.contains("temporarily unavailable")
        || lower.contains("timeout")
        || lower.contains("timed out")
        || lower.contains("internal server error")
        || lower.contains("server error")
        || lower.contains("server_error")
        || lower.contains("bad gateway")
        || lower.contains("service unavailable")
        || lower.contains("gateway timeout")
        || lower.contains("stream interrupted")
        || lower.contains("please retry")
        || lower.contains("upstream request failed")
        || lower.contains("upstream error")
        || lower.contains("empty response from provider")
        || has_retryable_http_status(&lower)
}

/// Match an HTTP status embedded in provider error text (`HTTP 520:`);
/// all 5xx are retryable (Evot `has_retryable_http_status`).
pub fn has_retryable_http_status(message: &str) -> bool {
    let mut parts = message.split_ascii_whitespace();
    while let Some(part) = parts.next() {
        if !part.eq_ignore_ascii_case("http") {
            continue;
        }
        let Some(status) = parts.next() else {
            return false;
        };
        let digits = status.trim_matches(|c: char| !c.is_ascii_digit());
        if digits.len() == 3 {
            if let Ok(code) = digits.parse::<u16>() {
                if (500..600).contains(&code) {
                    return true;
                }
            }
        }
    }
    false
}

/// Parse `Retry-After` / `Retry-After-Ms` headers into a millisecond
/// wait (pa-ai `parse_retry_after_ms`): the ms header wins, then the
/// seconds form, then the HTTP-date form measured against `now_ms`.
pub fn parse_retry_after_ms(headers: &[(String, String)], now_ms: i64) -> Option<u64> {
    let header_value = |name: &str| -> Option<String> {
        headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.clone())
    };
    if let Some(value) = header_value("retry-after-ms") {
        if let Ok(ms) = value.parse::<f64>() {
            if ms.is_finite() && ms >= 0.0 {
                return Some(ms as u64);
            }
        }
    }
    let raw = header_value("retry-after")?;
    if let Ok(seconds) = raw.parse::<f64>() {
        if seconds.is_finite() && seconds >= 0.0 {
            return Some((seconds * 1000.0) as u64);
        }
    }
    parse_http_date(&raw).map(|date_ms| (date_ms - now_ms).max(0) as u64)
}

/// Minimal IMF-fixdate parser (pa-ai `parse_http_date`).
fn parse_http_date(raw: &str) -> Option<i64> {
    let parts: Vec<&str> = raw.split_whitespace().collect();
    if parts.len() < 6 {
        return None;
    }
    let day: i64 = parts[1].parse().ok()?;
    let month = match parts[2].to_ascii_lowercase().as_str() {
        "jan" => 1,
        "feb" => 2,
        "mar" => 3,
        "apr" => 4,
        "may" => 5,
        "jun" => 6,
        "jul" => 7,
        "aug" => 8,
        "sep" => 9,
        "oct" => 10,
        "nov" => 11,
        "dec" => 12,
        _ => return None,
    };
    let year: i64 = parts[3].parse().ok()?;
    let time: Vec<&str> = parts[4].split(':').collect();
    if time.len() < 3 {
        return None;
    }
    let (h, m, s): (i64, i64, i64) = (
        time[0].parse().ok()?,
        time[1].parse().ok()?,
        time[2].parse().ok()?,
    );
    let days = days_from_civil(year, month, day);
    Some((days * 86_400 + h * 3600 + m * 60 + s) * 1000)
}

/// Howard Hinnant's civil-date algorithm (pa-ai `days_from_civil`).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backoff_schedule_matches_evot_constants() {
        let policy = RetryPolicy::new(10);
        // sample 0.5 → jitter exactly 1.0: 2000, 4000, 8000, 16000, cap 30000.
        assert_eq!(
            policy.schedule(&[0.5, 0.5, 0.5, 0.5, 0.5]),
            vec![2000, 4000, 8000, 16000, 30000]
        );
        assert_eq!(policy.delay_for_attempt(1, 0.0), 1600);
        assert_eq!(policy.delay_for_attempt(1, 1.0), 2400);
        assert_eq!(RetryPolicy::disabled().max_retries(), 0);
        assert_eq!(RetryPolicy::default().max_retries(), 10);
    }

    #[test]
    fn classification_and_retry_decisions() {
        assert_eq!(
            classify_provider_error(Some(429), "slow down", None),
            "rate_limited"
        );
        assert_eq!(
            classify_provider_error(Some(529), "", None),
            "overloaded"
        );
        assert_eq!(classify_provider_error(Some(401), "", None), "auth");
        assert_eq!(
            classify_provider_error(Some(413), "whatever", None),
            "context_overflow"
        );
        assert_eq!(
            classify_provider_error(Some(400), "prompt is too long", None),
            "context_overflow"
        );
        assert_eq!(
            classify_provider_error(None, "rate limit hit, prompt is too long", None),
            "transient" // non-overflow phrase vetoes overflow; keyword fallback retries
        );
        assert_eq!(
            classify_provider_error(None, "invalid argument", None),
            "other"
        );
        assert!(should_retry("transient", ""));
        assert!(should_retry("quota_limited", ""));
        assert!(!should_retry("auth", "try again"));
        assert!(!should_retry("model_not_found", "server error"));
        assert!(should_retry("api", "HTTP 503: service unavailable"));
        assert!(!should_retry("api", "prompt is too long, try again"));
        assert!(!should_retry("api", "invalid argument"));
    }

    #[test]
    fn retry_after_parsing() {
        let headers = |pairs: &[(&str, &str)]| {
            pairs
                .iter()
                .map(|(k, v)| (k.to_string(), v.to_string()))
                .collect::<Vec<_>>()
        };
        assert_eq!(
            parse_retry_after_ms(&headers(&[("Retry-After-Ms", "250")]), 0),
            Some(250)
        );
        assert_eq!(
            parse_retry_after_ms(&headers(&[("retry-after", "3")]), 0),
            Some(3000)
        );
        // Sun, 06 Nov 1994 08:49:37 GMT == 784111777 s epoch.
        assert_eq!(
            parse_retry_after_ms(
                &headers(&[("Retry-After", "Sun, 06 Nov 1994 08:49:37 GMT")]),
                784_111_000_000
            ),
            Some(777_000)
        );
        assert_eq!(parse_retry_after_ms(&headers(&[]), 0), None);
    }
}
