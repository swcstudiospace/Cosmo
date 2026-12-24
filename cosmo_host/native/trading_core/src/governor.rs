//! The risk governor (W3): the §6 standing limits as a pre-trade and
//! on-tick risk layer over the paper broker.
//!
//! Paper only. The governor loads its limits from the machine-readable
//! config (`cosmo_host/priv/trading/risk_limits.json`, embedded below —
//! the charter spec governs if the two ever disagree) and enforces, in
//! Decimal arithmetic only (no floats anywhere in a money/limit path):
//!
//! - the fixed paper book and the 2%-of-book per-position cap;
//! - the daily-loss halt (−2% on the day ⇒ all strategies halt until
//!   the next-day reset, the day boundary taken from event timestamps);
//! - the max-drawdown halt (−10% from peak ⇒ component halts,
//!   **latched**: resume only via [`Governor::owner_reset_drawdown`],
//!   an explicit owner-decision API — never automatic, never next-day);
//! - the liquidity floor (no fill where the modelled slippage exceeds
//!   the strategy's stated tolerance);
//! - the stale-data halt (a required feed older than its freshness
//!   bound halts the affected instruments automatically);
//! - the source-disagreement halt (reference sources disagreeing
//!   beyond tolerance halt the instrument, and the disagreement is
//!   recorded as a structured lesson candidate per the config's
//!   `on_halt` rule);
//! - the kill switches: global, per-strategy, and stale-data.
//!
//! **Halt reporting law:** every halt appends a structured
//! [`HaltReceipt`] to the governor's receipts log, readable via
//! [`Governor::receipts`]. A halt is a report, never a silent stop.
//!
//! **Permit issuance (F-1 full disposition):** the governor is the
//! only minter of the broker's `ExecutionPermit`. Its capability token
//! ([`GovernorToken`]) has a private constructor, so only this module
//! can mint one, and a permit is only handed out after every
//! applicable check has passed. The composing surface is
//! crate-visible only (F-5): external callers get exactly one
//! execution path — [`Governor::execute`] on a governor built from
//! the embedded §6 config, pricing its checks at the broker's own
//! configured slippage (F-2) — so no caller can mint a permit under
//! self-chosen permissive limits. The backtest engine runs as a
//! governed session through this module.

use crate::broker::{ExecutionPermit, Fill, OrderIntent, OrderRejection, PaperBroker, Side};
use crate::event::{EventKind, MarketEvent};
use crate::money::Decimal;
use crate::quality;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// The machine-readable §6 limits, embedded from the config file that
/// is this module's source of truth.
pub const RISK_LIMITS_JSON: &str = include_str!("../../../priv/trading/risk_limits.json");

/// Unforgeable capability minted only in this module: its constructor
/// is private, so only `crate::governor` can create one and thus mint
/// an `ExecutionPermit` (the F-1 seam, moved here from the backtest
/// engine by W3).
pub struct GovernorToken(());

impl GovernorToken {
    // Private: only this module (crate::governor) can call it.
    fn mint() -> Self {
        Self(())
    }
    #[cfg(test)]
    pub(crate) fn mint_for_tests() -> Self {
        Self(())
    }
}

/// The §6 limits, parsed from `risk_limits.json`. Percentages are kept
/// as signed basis-point-free integers exactly as the config states
/// them (percent of book / percent from peak); all comparisons convert
/// through `Decimal::mul_bps`, never floats.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct RiskLimits {
    /// Fixed paper book, paper USD.
    paper_book: Decimal,
    /// Max position, percent of the paper book (config: 2).
    max_position_pct_of_book: u32,
    /// Daily-loss halt threshold, percent of book (config: −2; stored
    /// as the positive magnitude 2).
    daily_loss_threshold_pct: u32,
    /// Max-drawdown halt threshold, percent from peak (config: −10;
    /// stored as the positive magnitude 10).
    max_drawdown_threshold_pct: u32,
    /// Cross-source disagreement tolerance, basis points (config-owned
    /// via `source_disagreement_halt.tolerance_bps` when the config
    /// states it; the W1 quality-gate default is only the fallback
    /// for pre-field configs — see `from_json`).
    disagreement_tolerance_bps: u32,
    /// Window, seconds, within which two ticks count as simultaneous
    /// for the disagreement check.
    disagreement_window_secs: i64,
}

/// Hand-written validating `Deserialize` (F-7): construction stays
/// behind the validated parsers only, so serde cannot bypass the
/// sign/range/positivity rules in `from_json`. Both the flat
/// serialized shape and the `risk_limits.json` config shape route
/// through those same rules.
impl<'de> Deserialize<'de> for RiskLimits {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Helper {
            paper_book: Decimal,
            max_position_pct_of_book: u32,
            daily_loss_threshold_pct: u32,
            max_drawdown_threshold_pct: u32,
            disagreement_tolerance_bps: u32,
            disagreement_window_secs: i64,
        }
        let value = serde_json::Value::deserialize(deserializer)
            .map_err(<D::Error as serde::de::Error>::custom)?;
        if matches!(value.get("paper_book"), Some(serde_json::Value::Object(_))) {
            return RiskLimits::from_json(&value.to_string())
                .map_err(<D::Error as serde::de::Error>::custom);
        }
        let helper: Helper =
            serde_json::from_value(value).map_err(<D::Error as serde::de::Error>::custom)?;
        let invalid = |msg: String| <D::Error as serde::de::Error>::custom(msg);
        if !helper.paper_book.is_positive() {
            return Err(invalid(format!(
                "risk_limits paper_book must be positive, got {}",
                helper.paper_book
            )));
        }
        for (name, pct) in [
            ("max_position_pct_of_book", helper.max_position_pct_of_book),
            ("daily_loss_threshold_pct", helper.daily_loss_threshold_pct),
            (
                "max_drawdown_threshold_pct",
                helper.max_drawdown_threshold_pct,
            ),
        ] {
            if pct == 0 || pct > 100 {
                return Err(invalid(format!(
                    "risk_limits {name} must be a percent in 1..=100, got {pct}"
                )));
            }
        }
        if helper.disagreement_tolerance_bps > 10_000 {
            return Err(invalid(format!(
                "risk_limits disagreement_tolerance_bps must be in 0..=10000, got {}",
                helper.disagreement_tolerance_bps
            )));
        }
        if helper.disagreement_window_secs <= 0 {
            return Err(invalid(format!(
                "risk_limits disagreement_window_secs must be positive, got {}",
                helper.disagreement_window_secs
            )));
        }
        Ok(RiskLimits {
            paper_book: helper.paper_book,
            max_position_pct_of_book: helper.max_position_pct_of_book,
            daily_loss_threshold_pct: helper.daily_loss_threshold_pct,
            max_drawdown_threshold_pct: helper.max_drawdown_threshold_pct,
            disagreement_tolerance_bps: helper.disagreement_tolerance_bps,
            disagreement_window_secs: helper.disagreement_window_secs,
        })
    }
}

/// Recover the raw JSON number token at an exact object `path`
/// (F-18): structure-aware scan mirroring the parsed `Value` —
/// strings are skipped as strings, other objects are traversed
/// properly, and the last duplicate key wins (as in `serde_json`).
/// Exact decimal/exponent spellings survive without the crate-wide
/// `arbitrary_precision` feature; `None` falls back to the parsed
/// `Number` spelling at the call site.
fn raw_number_text_at_path(json: &str, path: &[&str]) -> Option<String> {
    struct Scanner<'a> {
        text: &'a str,
        bytes: &'a [u8],
        pos: usize,
    }
    impl Scanner<'_> {
        fn peek(&self) -> Option<u8> {
            self.bytes.get(self.pos).copied()
        }
        fn skip_ws(&mut self) {
            while matches!(self.peek(), Some(b' ' | b'\t' | b'\n' | b'\r')) {
                self.pos += 1;
            }
        }
        fn parse_string(&mut self) -> Option<String> {
            if self.peek() != Some(b'"') {
                return None;
            }
            self.pos += 1;
            let mut out: Vec<u8> = Vec::new();
            loop {
                let b = self.peek()?;
                self.pos += 1;
                match b {
                    b'"' => return String::from_utf8(out).ok(),
                    b'\\' => {
                        let esc = self.peek()?;
                        self.pos += 1;
                        match esc {
                            b'"' => out.push(b'"'),
                            b'\\' => out.push(b'\\'),
                            b'/' => out.push(b'/'),
                            b'b' => out.push(8),
                            b'f' => out.push(12),
                            b'n' => out.push(b'\n'),
                            b'r' => out.push(b'\r'),
                            b't' => out.push(b'\t'),
                            b'u' => {
                                let hex = self.text.get(self.pos..self.pos + 4)?;
                                let mut cp = u32::from_str_radix(hex, 16).ok()?;
                                self.pos += 4;
                                if (0xD800..0xDC00).contains(&cp)
                                    && self.bytes.get(self.pos) == Some(&b'\\')
                                    && self.bytes.get(self.pos + 1) == Some(&b'u')
                                {
                                    let lo_hex = self.text.get(self.pos + 2..self.pos + 6)?;
                                    let lo = u32::from_str_radix(lo_hex, 16).ok()?;
                                    if (0xDC00..0xE000).contains(&lo) {
                                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                                        self.pos += 6;
                                    }
                                }
                                let ch = char::from_u32(cp)?;
                                let mut buf = [0u8; 4];
                                out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
                            }
                            _ => return None,
                        }
                    }
                    _ => out.push(b),
                }
            }
        }
        fn skip_value(&mut self) -> bool {
            self.skip_ws();
            match self.peek() {
                Some(b'"') => self.parse_string().is_some(),
                Some(b'{') => {
                    self.pos += 1;
                    self.skip_ws();
                    if self.peek() == Some(b'}') {
                        self.pos += 1;
                        return true;
                    }
                    loop {
                        self.skip_ws();
                        if self.parse_string().is_none() || self.skip_value_colon().is_none() {
                            return false;
                        }
                        if !self.skip_value() {
                            return false;
                        }
                        self.skip_ws();
                        match self.peek() {
                            Some(b',') => self.pos += 1,
                            Some(b'}') => {
                                self.pos += 1;
                                return true;
                            }
                            _ => return false,
                        }
                    }
                }
                Some(b'[') => {
                    self.pos += 1;
                    self.skip_ws();
                    if self.peek() == Some(b']') {
                        self.pos += 1;
                        return true;
                    }
                    loop {
                        if !self.skip_value() {
                            return false;
                        }
                        self.skip_ws();
                        match self.peek() {
                            Some(b',') => self.pos += 1,
                            Some(b']') => {
                                self.pos += 1;
                                return true;
                            }
                            _ => return false,
                        }
                    }
                }
                Some(_) => {
                    let start = self.pos;
                    while matches!(self.peek(), Some(b) if !matches!(b, b' ' | b'\t' | b'\n' | b'\r' | b',' | b'}' | b']')) {
                        self.pos += 1;
                    }
                    self.pos > start
                }
                None => false,
            }
        }
        fn skip_value_colon(&mut self) -> Option<()> {
            self.skip_ws();
            if self.peek() == Some(b':') {
                self.pos += 1;
                Some(())
            } else {
                None
            }
        }
        fn value_at_path(&mut self, path: &[&str]) -> Option<String> {
            self.skip_ws();
            if path.is_empty() {
                let start = self.pos;
                while matches!(self.peek(), Some(b) if b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.' | b'e' | b'E')) {
                    self.pos += 1;
                }
                if self.pos == start {
                    return None;
                }
                return self.text.get(start..self.pos).map(str::to_string);
            }
            if self.peek() != Some(b'{') {
                return None;
            }
            self.pos += 1;
            self.skip_ws();
            if self.peek() == Some(b'}') {
                self.pos += 1;
                return None;
            }
            let mut found = None;
            loop {
                self.skip_ws();
                let key = self.parse_string()?;
                self.skip_value_colon()?;
                self.skip_ws();
                if key == path[0] {
                    let value_start = self.pos;
                    found = self.value_at_path(&path[1..]);
                    if found.is_none() {
                        // F-25: a matching key whose value cannot
                        // yield the path (non-object intermediate,
                        // non-number leaf) may return `None` without
                        // consuming the value, aborting the scan
                        // before later duplicates. Rewind and skip
                        // the whole value, then keep scanning so
                        // the last duplicate still wins.
                        self.pos = value_start;
                        if !self.skip_value() {
                            return None;
                        }
                    }
                } else if !self.skip_value() {
                    return None;
                }
                self.skip_ws();
                match self.peek() {
                    Some(b',') => self.pos += 1,
                    Some(b'}') => {
                        self.pos += 1;
                        break;
                    }
                    _ => return None,
                }
            }
            found
        }
    }
    let mut scanner = Scanner {
        text: json,
        bytes: json.as_bytes(),
        pos: 0,
    };
    scanner.value_at_path(path)
}

/// Expand JSON exponent notation (`123.45e-2`) into the plain decimal
/// string `Decimal::parse` accepts, by shifting digits — exact for
/// every input, with no float ever involved (F-4). Out-of-range
/// exponents fail closed instead of allocating an unbounded string.
fn expand_exponent_notation(text: &str) -> Result<String, String> {
    let (mantissa, exp_text) = text
        .split_once(['e', 'E'])
        .ok_or_else(|| format!("invalid exponent notation: {text:?}"))?;
    let exponent: i32 = exp_text
        .parse()
        .map_err(|_| format!("invalid exponent in {text:?}"))?;
    let (negative, mantissa) = match mantissa.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, mantissa),
    };
    if mantissa.starts_with('+') {
        return Err(format!("invalid exponent notation: {text:?}"));
    }
    let (int_part, frac_part) = match mantissa.split_once('.') {
        Some((a, b)) => (a, b),
        None => (mantissa, ""),
    };
    if (int_part.is_empty() && frac_part.is_empty())
        || !int_part.chars().all(|c| c.is_ascii_digit())
        || !frac_part.chars().all(|c| c.is_ascii_digit())
    {
        return Err(format!("invalid exponent notation: {text:?}"));
    }
    let digits = format!("{int_part}{frac_part}");
    let digits = digits.trim_start_matches('0');
    if digits.is_empty() {
        return Ok("0".to_string());
    }
    let shift = exponent
        .checked_sub(frac_part.len() as i32)
        .ok_or_else(|| format!("exponent out of range: {text:?}"))?;
    if shift.unsigned_abs() > 4096 {
        return Err(format!("exponent out of range: {text:?}"));
    }
    let plain = if shift >= 0 {
        format!("{digits}{}", "0".repeat(shift as usize))
    } else {
        let pos = digits.len() as i64 + shift as i64;
        if pos > 0 {
            let pos = pos as usize;
            format!("{}.{}", &digits[..pos], &digits[pos..])
        } else {
            format!("0.{}{digits}", "0".repeat((-pos) as usize))
        }
    };
    Ok(if negative {
        format!("-{plain}")
    } else {
        plain
    })
}

impl RiskLimits {
    /// Fixed paper book, paper USD (read-only; construction is via
    /// the validated `from_json`/`embedded` parsers only, F-5).
    pub fn paper_book(&self) -> Decimal {
        self.paper_book
    }
    /// Max position, percent of the paper book.
    pub fn max_position_pct_of_book(&self) -> u32 {
        self.max_position_pct_of_book
    }
    /// Daily-loss halt threshold magnitude, percent of book.
    pub fn daily_loss_threshold_pct(&self) -> u32 {
        self.daily_loss_threshold_pct
    }
    /// Max-drawdown halt threshold magnitude, percent from peak.
    pub fn max_drawdown_threshold_pct(&self) -> u32 {
        self.max_drawdown_threshold_pct
    }
    /// Cross-source disagreement tolerance, basis points.
    pub fn disagreement_tolerance_bps(&self) -> u32 {
        self.disagreement_tolerance_bps
    }
    /// Disagreement simultaneity window, seconds.
    pub fn disagreement_window_secs(&self) -> i64 {
        self.disagreement_window_secs
    }

    /// Parse the config JSON. Numbers are read as integers via
    /// `serde_json`'s integer accessors — no float ever enters a
    /// limit path.
    pub fn from_json(text: &str) -> Result<Self, String> {
        let value: serde_json::Value =
            serde_json::from_str(text).map_err(|e| format!("risk_limits.json parse: {e}"))?;
        // Signed getters with per-field sign validation (F-6): the
        // config states the halt thresholds as negative percents
        // (-2, -10 — stored here as positive magnitudes) and the
        // position cap as a positive percent. Any other sign, zero,
        // or a percent above 100 is a config error, never silently
        // coerced by `unsigned_abs`.
        let get_signed = |path: &[&str]| -> Result<i64, String> {
            let mut cur = &value;
            for key in path {
                cur = cur
                    .get(key)
                    .ok_or_else(|| format!("risk_limits.json missing {}", path.join(".")))?;
            }
            // Exact integer path (F-20): integer fields reject any
            // float spelling ('.'/'e'/'E') outright. Without
            // `arbitrary_precision` serde_json has already rounded
            // such spellings through f64 (e.g. 9007199254740993.0
            // arrives as ...992), so magnitude bounds cannot detect
            // the loss; `is_f64` plus the exact source token guard it.
            // Plain integer spellings parse exactly as i64/u64.
            let serde_json::Value::Number(number) = cur else {
                return Err(format!(
                    "risk_limits.json {} is not an integer",
                    path.join(".")
                ));
            };
            let float_spelling = number.is_f64()
                || raw_number_text_at_path(text, path)
                    .is_some_and(|raw| raw.contains(['.', 'e', 'E']));
            if float_spelling {
                return Err(format!(
                    "risk_limits.json {} is not an integer: {number}",
                    path.join(".")
                ));
            }
            match number.as_i64() {
                Some(n) => Ok(n),
                None => Err(format!(
                    "risk_limits.json {} is not an integer: {number}",
                    path.join(".")
                )),
            }
        };
        let get_positive_pct = |path: &[&str]| -> Result<u32, String> {
            let n = get_signed(path)?;
            if n <= 0 || n > 100 {
                return Err(format!(
                    "risk_limits.json {} must be a percent in 1..=100, got {n}",
                    path.join(".")
                ));
            }
            Ok(n as u32)
        };
        let get_negative_pct_magnitude = |path: &[&str]| -> Result<u32, String> {
            let n = get_signed(path)?;
            if !(-100..=-1).contains(&n) {
                return Err(format!(
                    "risk_limits.json {} must be a negative percent in -100..=-1, got {n}",
                    path.join(".")
                ));
            }
            Ok(n.unsigned_abs() as u32)
        };
        // Fractional / >i64 amounts are accepted (F-7): parse the
        // JSON number text through `Decimal` (exponent form via f64
        // formatting, trailing fraction zeros trimmed) instead of
        // `as_i64` + `Decimal::from_i64`, which rejected both.
        let book_value = value
            .get("paper_book")
            .and_then(|b| b.get("amount"))
            .ok_or_else(|| "risk_limits.json missing paper_book.amount".to_string())?;
        let serde_json::Value::Number(book_number) = book_value else {
            return Err("risk_limits.json paper_book.amount is not a number".to_string());
        };
        // Exact source text for this one field (F-12 r2): without
        // the crate-wide `arbitrary_precision` feature, serde_json
        // would route fractional/exponent spellings through f64 and
        // lose precision, so recover the raw token from the input
        // text; fall back to the parsed Number's spelling otherwise.
        let book_text = raw_number_text_at_path(text, &["paper_book", "amount"])
            .unwrap_or_else(|| book_number.to_string());
        // Exponent form expands exactly (digit shifting, never f64,
        // F-4).
        let book_text = if book_text.contains(['e', 'E']) {
            expand_exponent_notation(&book_text).map_err(|e| {
                format!("risk_limits.json paper_book.amount is not a finite number: {e}")
            })?
        } else {
            book_text
        };
        let book_text = if book_text.contains('.') {
            book_text.trim_end_matches('0').trim_end_matches('.').to_string()
        } else {
            book_text
        };
        let book = Decimal::parse(&book_text).map_err(|e| {
            format!("risk_limits.json paper_book.amount is not a decimal number: {e}")
        })?;
        if !book.is_positive() {
            return Err(format!(
                "risk_limits.json paper_book.amount must be positive, got {book}"
            ));
        }
        // Disagreement tolerance/window are config-owned when the
        // config states them (F-7); absent fields fall back to the
        // quality-gate defaults for pre-field configs.
        let disagreement_tolerance_bps = if value
            .get("source_disagreement_halt")
            .and_then(|d| d.get("tolerance_bps"))
            .is_some()
        {
            let n = get_signed(&["source_disagreement_halt", "tolerance_bps"])?;
            if !(0..=10_000).contains(&n) {
                return Err(format!(
                    "risk_limits.json source_disagreement_halt.tolerance_bps must be in 0..=10000, got {n}"
                ));
            }
            n as u32
        } else {
            quality::DEFAULT_PRICE_TOLERANCE_BPS
        };
        let disagreement_window_secs = if value
            .get("source_disagreement_halt")
            .and_then(|d| d.get("window_secs"))
            .is_some()
        {
            let n = get_signed(&["source_disagreement_halt", "window_secs"])?;
            if n <= 0 {
                return Err(format!(
                    "risk_limits.json source_disagreement_halt.window_secs must be positive, got {n}"
                ));
            }
            n
        } else {
            quality::DEFAULT_PRICE_WINDOW_SECS
        };
        Ok(RiskLimits {
            paper_book: book,
            max_position_pct_of_book: get_positive_pct(&["max_position_pct_of_book"])?,
            daily_loss_threshold_pct: get_negative_pct_magnitude(&[
                "daily_loss_halt",
                "threshold_pct_of_book",
            ])?,
            max_drawdown_threshold_pct: get_negative_pct_magnitude(&[
                "max_drawdown_halt",
                "threshold_pct_from_peak",
            ])?,
            disagreement_tolerance_bps,
            disagreement_window_secs,
        })
    }

    /// The limits from the embedded config file.
    pub fn embedded() -> Result<Self, String> {
        Self::from_json(RISK_LIMITS_JSON)
    }

    /// The per-position cap in paper USD: book × pct%.
    pub fn position_cap(&self) -> Result<Decimal, String> {
        let bps = self
            .max_position_pct_of_book
            .checked_mul(100)
            .ok_or_else(|| "max_position_pct_of_book overflows bps conversion".to_string())?;
        self.paper_book.mul_bps(bps)
    }

    /// The daily-loss threshold in paper USD: book × pct%.
    pub fn daily_loss_threshold(&self) -> Result<Decimal, String> {
        let bps = self
            .daily_loss_threshold_pct
            .checked_mul(100)
            .ok_or_else(|| "daily_loss_threshold_pct overflows bps conversion".to_string())?;
        self.paper_book.mul_bps(bps)
    }

    /// The max-drawdown threshold for a peak: peak × pct% (checked).
    pub fn drawdown_threshold_for(&self, peak: Decimal) -> Result<Decimal, String> {
        let bps = self
            .max_drawdown_threshold_pct
            .checked_mul(100)
            .ok_or_else(|| "max_drawdown_threshold_pct overflows bps conversion".to_string())?;
        peak.mul_bps(bps)
    }
}

/// Which §6 limit fired.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HaltKind {
    DailyLoss,
    MaxDrawdown,
    /// An explicit owner reset of a latched drawdown halt — distinct
    /// from the halt firing so receipts consumers need not parse detail.
    DrawdownReset,
    StaleData,
    SourceDisagreement,
    /// An operator cleared an instrument halt (F-6 audit trail).
    InstrumentHaltCleared,
    KillSwitchGlobal,
    KillSwitchStrategy,
    KillSwitchStaleData,
    /// An operator reset all kill switches (F-3 audit trail: every
    /// resume via this path is receipted with its timestamp).
    KillSwitchesReset,
    /// A tick from an earlier day than the last seen day: the stream
    /// is non-monotonic, so the governor halts (stale-data kill)
    /// instead of silently ignoring the tick (F-5).
    NonMonotonicStream,
    /// Marked-equity arithmetic overflowed on a tick (F-6): the
    /// instrument is halted and receipted instead of aborting the
    /// session, so pending orders are rejected through the gate.
    MarkingOverflow,
}

/// A source disagreement, recorded as a lesson candidate per the
/// config's `on_halt: record_disagreement_as_lesson_candidate` rule.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LessonCandidate {
    pub instrument: String,
    pub detail: String,
    pub event_ids: Vec<String>,
    pub recorded_ts: i64,
}

/// One halt, receipted. `triggering_values` carries the exact Decimal /
/// integer values that tripped the limit, as strings, so a receipt is
/// auditable without re-running anything.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HaltReceipt {
    pub seq: u64,
    pub kind: HaltKind,
    /// Instrument scope, when the halt is instrument-scoped.
    pub instrument: Option<String>,
    /// Strategy scope, when the halt is strategy-scoped.
    pub strategy_id: Option<String>,
    pub detail: String,
    pub triggering_values: BTreeMap<String, String>,
    /// Event-timestamp of the tick/check that fired the halt.
    pub timestamp: i64,
    /// Set only for source-disagreement halts.
    pub lesson_candidate: Option<LessonCandidate>,
}

fn day_of(ts: i64) -> i64 {
    ts.div_euclid(86_400)
}

/// The governor. Owns the halt state and the receipts log; the broker
/// stays arithmetic-only behind it.
#[derive(Debug, Clone)]
pub struct Governor {
    limits: RiskLimits,
    /// The broker's modelled slippage, basis points (the liquidity
    /// floor compares this against each strategy's stated tolerance).
    /// Read by the crate-internal pre_trade gate; production execution
    /// derives slippage from the broker itself (F-2), so in the lib
    /// build this reads as dead — retained deliberately, not vestigial.
    #[allow(dead_code)]
    modelled_slippage_bps: u32,
    // Equity tracking (daily-loss + drawdown).
    last_ts: Option<i64>,
    current_day: Option<i64>,
    day_start_equity: Option<Decimal>,
    peak_equity: Option<Decimal>,
    last_equity: Option<Decimal>,
    daily_halted: bool,
    drawdown_latched: bool,
    // Kill switches.
    global_kill: bool,
    strategy_kills: BTreeSet<String>,
    stale_data_kill: bool,
    // Instrument halts (stale data / disagreement).
    halted_instruments: BTreeSet<String>,
    /// Receipted instrument faults, keyed
    /// `"{kind:?}|{instrument}|{event_ids}"` (F-3): dedup is per
    /// (kind, instrument, event ids), not per instrument — a
    /// disagreement arriving after a stale-data halt on the same
    /// instrument is a different fault and must still receipt (with
    /// its lesson candidate), while re-checking the identical fault
    /// stays silent. `flag.detail` is deliberately excluded: the
    /// stale detail embeds the tick age and `now_ts`, so including
    /// it would re-receipt the same stale tick at every later check.
    halted_faults: BTreeSet<String>,
    // Receipts log.
    receipts: Vec<HaltReceipt>,
    next_receipt_seq: u64,
}

impl Governor {
    /// Crate-visible (F-5): the only public constructor is
    /// `from_embedded_config`, so no external caller can build a
    /// governor over self-chosen permissive limits and mint permits
    /// the broker would accept.
    pub(crate) fn new(limits: RiskLimits, modelled_slippage_bps: u32) -> Self {
        Governor {
            limits,
            modelled_slippage_bps,
            last_ts: None,
            current_day: None,
            day_start_equity: None,
            peak_equity: None,
            last_equity: None,
            daily_halted: false,
            drawdown_latched: false,
            global_kill: false,
            strategy_kills: BTreeSet::new(),
            stale_data_kill: false,
            halted_instruments: BTreeSet::new(),
            halted_faults: BTreeSet::new(),
            receipts: Vec::new(),
            next_receipt_seq: 1,
        }
    }

    /// A governor over the embedded §6 config. No slippage argument
    /// (F-10 r2): production execution prices its checks at the
    /// broker's configured slippage (`execute`, F-2), so a
    /// caller-supplied modelled slippage here was dead and
    /// misleading; the retained field serves only crate-internal
    /// `pre_trade` tests via `Governor::new`.
    pub fn from_embedded_config() -> Result<Self, String> {
        Ok(Self::new(RiskLimits::embedded()?, 0))
    }

    pub fn limits(&self) -> &RiskLimits {
        &self.limits
    }

    /// The receipts log: every halt this governor has fired, in order.
    pub fn receipts(&self) -> &[HaltReceipt] {
        &self.receipts
    }

    pub fn is_daily_halted(&self) -> bool {
        self.daily_halted
    }

    pub fn is_drawdown_latched(&self) -> bool {
        self.drawdown_latched
    }

    pub fn is_instrument_halted(&self, instrument: &str) -> bool {
        self.halted_instruments.contains(instrument)
    }

    #[allow(clippy::too_many_arguments)]
    fn record(
        &mut self,
        kind: HaltKind,
        instrument: Option<String>,
        strategy_id: Option<String>,
        detail: String,
        triggering_values: BTreeMap<String, String>,
        timestamp: i64,
        lesson_candidate: Option<LessonCandidate>,
    ) -> HaltReceipt {
        // F-36: the reset backdating floor is the latest receipted
        // timestamp, not only the last on_tick — check_stale/
        // check_disagreement/record_* receipts carry later ts than
        // last_ts, and a reset must never precede them in the log.
        self.last_ts = Some(self.last_ts.map_or(timestamp, |l| l.max(timestamp)));
        let receipt = HaltReceipt {
            seq: self.next_receipt_seq,
            kind,
            instrument,
            strategy_id,
            detail,
            triggering_values,
            timestamp,
            lesson_candidate,
        };
        self.next_receipt_seq += 1;
        self.receipts.push(receipt.clone());
        receipt
    }

    /// On-tick equity evaluation: day rollover (the daily-loss reset
    /// path), then the daily-loss and drawdown checks against `equity`
    /// marked at this tick. Returns the receipts fired by this tick
    /// (empty when nothing tripped). A latched drawdown is **never**
    /// cleared here — not by a new day, not by recovery.
    pub fn on_tick(&mut self, ts: i64, equity: Decimal) -> Vec<HaltReceipt> {
        let mut fired = Vec::new();
        let today = day_of(ts);
        // Non-monotonic stream (F-4/F-5): ANY tick earlier in
        // timestamp than the last accepted tick — same-day regression
        // included — is exactly the stale/corrupt-feed condition the
        // halts exist for. Trip the stale-data kill (blocks every
        // later pre-trade) and receipt once; the tick itself never
        // moves last_ts/day_start/peak/last equity, so it cannot mask
        // or fabricate daily-loss/drawdown state nor become the
        // prior-close rebase. Equal timestamps stay accepted (distinct
        // replay ticks may share one). Repeated regressed ticks while
        // already halted add no further receipts (F-3 dedup).
        if let Some(last_ts) = self.last_ts {
            if ts < last_ts {
                if !self.stale_data_kill {
                    self.stale_data_kill = true;
                    let mut values = BTreeMap::new();
                    if let Some(day) = self.current_day {
                        values.insert("current_day".to_string(), day.to_string());
                    }
                    values.insert("tick_day".to_string(), today.to_string());
                    values.insert("last_ts".to_string(), last_ts.to_string());
                    values.insert("tick_ts".to_string(), ts.to_string());
                    fired.push(self.record(
                        HaltKind::NonMonotonicStream,
                        None,
                        None,
                        format!(
                            "non-monotonic tick stream: tick ts {ts} is earlier than the last accepted ts {last_ts}; stale-data kill tripped, all strategies halted"
                        ),
                        values,
                        ts,
                        None,
                    ));
                }
                return fired;
            }
        }
        self.last_ts = Some(ts);
        match self.current_day {
            None => {
                self.current_day = Some(today);
                self.day_start_equity = Some(equity);
                self.peak_equity = Some(equity);
            }
            Some(day) if today > day => {
                // Next-day reset: re-base at the *prior close*
                // (the last equity of the previous day, F-5) so an
                // overnight gap counts in today's loss instead of
                // being absorbed into the new day's start. The
                // daily-loss halt clears; the drawdown latch does not.
                self.current_day = Some(today);
                self.day_start_equity = Some(self.last_equity.unwrap_or(equity));
                self.daily_halted = false;
            }
            _ => {}
        }
        if let Some(peak) = self.peak_equity {
            if equity > peak {
                self.peak_equity = Some(equity);
            }
        }
        self.last_equity = Some(equity);

        // Daily-loss halt: book down threshold% from the day's start.
        // A failed threshold/subtraction computation fails closed
        // (F-8): halt + receipt, never a silent pass.
        if !self.daily_halted {
            if let Some(start) = self.day_start_equity {
                let computed = match (
                    self.limits.daily_loss_threshold(),
                    start.checked_sub(equity),
                ) {
                    (Ok(threshold), Ok(loss)) => Ok((threshold, loss)),
                    (Err(e), _) => Err(e),
                    (_, Err(e)) => Err(e),
                };
                match computed {
                    Ok((threshold, loss)) if loss.is_positive() && loss >= threshold => {
                        self.daily_halted = true;
                        let mut values = BTreeMap::new();
                        values.insert("day_start_equity".to_string(), start.to_string());
                        values.insert("equity".to_string(), equity.to_string());
                        values.insert("loss".to_string(), loss.to_string());
                        values.insert("threshold".to_string(), threshold.to_string());
                        fired.push(self.record(
                            HaltKind::DailyLoss,
                            None,
                            None,
                            format!(
                                "daily loss {loss} reached the {threshold} threshold (day start {start}, equity {equity}); all strategies halted until next-day reset"
                            ),
                            values,
                            ts,
                            None,
                        ));
                    }
                    Ok(_) => {}
                    Err(e) => {
                        self.daily_halted = true;
                        let mut values = BTreeMap::new();
                        values.insert("day_start_equity".to_string(), start.to_string());
                        values.insert("equity".to_string(), equity.to_string());
                        values.insert("error".to_string(), e.clone());
                        fired.push(self.record(
                            HaltKind::DailyLoss,
                            None,
                            None,
                            format!(
                                "daily-loss limit computation failed ({e}); failing closed: all strategies halted until next-day reset (day start {start}, equity {equity})"
                            ),
                            values,
                            ts,
                            None,
                        ));
                    }
                }
            }
        }

        // Max-drawdown halt: down threshold% from peak. Latches.
        // As above, arithmetic failure fails closed (F-8).
        if !self.drawdown_latched {
            if let Some(peak) = self.peak_equity {
                let computed = match (
                    self.limits.drawdown_threshold_for(peak),
                    peak.checked_sub(equity),
                ) {
                    (Ok(threshold), Ok(drawdown)) => Ok((threshold, drawdown)),
                    (Err(e), _) => Err(e),
                    (_, Err(e)) => Err(e),
                };
                match computed {
                    Ok((threshold, drawdown))
                        if drawdown.is_positive() && drawdown >= threshold =>
                    {
                        self.drawdown_latched = true;
                        let mut values = BTreeMap::new();
                        values.insert("peak_equity".to_string(), peak.to_string());
                        values.insert("equity".to_string(), equity.to_string());
                        values.insert("drawdown".to_string(), drawdown.to_string());
                        values.insert("threshold".to_string(), threshold.to_string());
                        fired.push(self.record(
                            HaltKind::MaxDrawdown,
                            None,
                            None,
                            format!(
                                "drawdown {drawdown} from peak {peak} reached the threshold; component halted, latched pending an explicit owner reset"
                            ),
                            values,
                            ts,
                            None,
                        ));
                    }
                    Ok(_) => {}
                    Err(e) => {
                        self.drawdown_latched = true;
                        let mut values = BTreeMap::new();
                        values.insert("peak_equity".to_string(), peak.to_string());
                        values.insert("equity".to_string(), equity.to_string());
                        values.insert("error".to_string(), e.clone());
                        fired.push(self.record(
                            HaltKind::MaxDrawdown,
                            None,
                            None,
                            format!(
                                "max-drawdown limit computation failed ({e}); failing closed: component halted, latched pending an explicit owner reset (peak {peak}, equity {equity})"
                            ),
                            values,
                            ts,
                            None,
                        ));
                    }
                }
            }
        }
        fired
    }

    /// The explicit owner reset for the latched drawdown halt — the
    /// ONLY path that resumes a drawdown-halted component. Clears
    /// the drawdown latch and re-bases the peak at the last equity,
    /// and receipts the reset itself naming the owning caller.
    ///
    /// F-6: `owner_id` must be non-empty (the accountable owner
    /// identity recorded in the receipt; an empty owner is refused
    /// and nothing is cleared). This reset clears the drawdown latch
    /// ONLY — regardless of the reset timestamp's day it never
    /// re-bases the day and never clears an active daily-loss halt;
    /// that halt resumes solely via the next-day `on_tick` rollover.
    pub fn owner_reset_drawdown(&mut self, owner_id: &str, ts: i64) -> Option<HaltReceipt> {
        if owner_id.is_empty() || !self.drawdown_latched {
            return None;
        }
        let reset_day = day_of(ts);
        // Stale reset (F-14 r2): `ts` earlier than the last tick —
        // same-day earlier included — must not clear the latch or
        // backdate the audit receipt before the tick it resets
        // after; `ts` before the last tick's day likewise.
        if let Some(last_ts) = self.last_ts {
            if ts < last_ts {
                return None;
            }
        }
        if let Some(day) = self.current_day {
            if reset_day < day {
                return None;
            }
        }
        self.drawdown_latched = false;
        if let Some(equity) = self.last_equity {
            self.peak_equity = Some(equity);
        }
        let mut values = BTreeMap::new();
        values.insert("owner".to_string(), owner_id.to_string());
        values.insert(
            "daily_halted_at_reset".to_string(),
            self.daily_halted.to_string(),
        );
        if let Some(equity) = self.last_equity {
            values.insert("equity_at_reset".to_string(), equity.to_string());
        }
        Some(self.record(
            HaltKind::DrawdownReset,
            None,
            None,
            "owner reset: latched max-drawdown halt cleared by explicit owner decision; peak re-based at current equity; day and any active daily-loss halt untouched (daily halt resumes only via next-day rollover)".to_string(),
            values,
            ts,
            None,
        ))
    }

    /// Stale-data halt: any price tick in `events` older than its
    /// feed's freshness bound at `now_ts` halts its instrument.
    /// Returns the receipts fired (one per newly halted instrument).
    pub fn check_stale(&mut self, events: &[MarketEvent], now_ts: i64) -> Vec<HaltReceipt> {
        let mut fired = Vec::new();
        for flag in quality::check_staleness(events, now_ts) {
            // The flag names one event; find its instrument. A flag
            // with no event ids names nothing — skip it, never panic.
            let Some(first_id) = flag.event_ids.first() else {
                continue;
            };
            let instrument = events
                .iter()
                .find(|e| e.event_id == *first_id)
                .map(|e| e.instrument.clone());
            if let Some(instrument) = instrument {
                // F-3: halt the instrument, but receipt per
                // (kind, instrument, fault) — re-checking the
                // identical fault is silent, a different fault kind
                // on an already-halted instrument still receipts.
                self.halted_instruments.insert(instrument.clone());
                // One receipt per halt episode (F-15 r2): keyed by
                // (kind, instrument) only — successive stale ticks
                // (new event ids, same sustained feed) must not
                // mint unbounded receipts for direct callers either.
                let fault_key = format!("{:?}|{}", HaltKind::StaleData, instrument);
                if self.halted_faults.insert(fault_key) {
                    let mut values = BTreeMap::new();
                    values.insert("now_ts".to_string(), now_ts.to_string());
                    values.insert("flag_detail".to_string(), flag.detail.clone());
                    fired.push(self.record(
                        HaltKind::StaleData,
                        Some(instrument),
                        None,
                        format!("stale-data halt: {}", flag.detail),
                        values,
                        now_ts,
                        None,
                    ));
                }
            }
        }
        fired
    }

    /// Source-disagreement halt: reference ticks for an instrument
    /// disagreeing beyond tolerance halt the instrument, and each
    /// newly halted instrument's disagreement is recorded as a lesson
    /// candidate. Returns the receipts fired.
    pub fn check_disagreement(&mut self, events: &[MarketEvent]) -> Vec<HaltReceipt> {
        let mut fired = Vec::new();
        let flags = quality::check_price_disagreement(
            events,
            self.limits.disagreement_tolerance_bps,
            self.limits.disagreement_window_secs,
        );
        for flag in flags {
            // A flag with no event ids names nothing — skip, never panic.
            let Some(first_id) = flag.event_ids.first() else {
                continue;
            };
            let first_event = events.iter().find(|e| e.event_id == *first_id);
            let instrument = first_event.map(|e| e.instrument.clone());
            if let Some(instrument) = instrument {
                // F-3: halt the instrument, but receipt per
                // (kind, instrument, fault): a disagreement on an
                // instrument already halted for stale data is a new
                // fault and must still receipt with its lesson
                // candidate; re-checking the identical disagreement
                // appends nothing.
                self.halted_instruments.insert(instrument.clone());
                // One receipt per halt episode (F-6): keyed by
                // (kind, instrument) only, not event ids — the
                // backtest re-checks every tick over the latest tick
                // per source, so each new tick would otherwise mint a
                // fresh event-id pair and receipt the same sustained
                // disagreement again. `clear_instrument_halt` drops
                // the key, so a later episode receipts anew.
                let fault_key = format!("{:?}|{}", HaltKind::SourceDisagreement, instrument);
                if self.halted_faults.insert(fault_key) {
                    // Detection completes at the later tick of the
                    // disagreeing pair, so the receipt (and lesson)
                    // stamp that tick, not the earlier first event.
                    let ts = events
                        .iter()
                        .filter(|e| flag.event_ids.contains(&e.event_id))
                        .map(|e| e.event_ts)
                        .max()
                        .unwrap_or(0);
                    let lesson = LessonCandidate {
                        instrument: instrument.clone(),
                        detail: flag.detail.clone(),
                        event_ids: flag.event_ids.clone(),
                        recorded_ts: ts,
                    };
                    let mut values = BTreeMap::new();
                    values.insert(
                        "tolerance_bps".to_string(),
                        self.limits.disagreement_tolerance_bps.to_string(),
                    );
                    values.insert("flag_detail".to_string(), flag.detail.clone());
                    fired.push(self.record(
                        HaltKind::SourceDisagreement,
                        Some(instrument),
                        None,
                        format!(
                            "source-disagreement halt: {}; disagreement recorded as a lesson candidate",
                            flag.detail
                        ),
                        values,
                        ts,
                        Some(lesson),
                    ));
                }
            }
        }
        fired
    }

    /// Halt an instrument for marked-equity arithmetic overflow
    /// (F-6), receipted once per distinct fault. Pending orders on
    /// the instrument are then rejected through the pre-trade gate
    /// instead of the session aborting.
    pub fn record_marking_overflow(
        &mut self,
        instrument: &str,
        ts: i64,
        detail: String,
    ) -> Option<HaltReceipt> {
        self.halted_instruments.insert(instrument.to_string());
        // One receipt per halt episode (F-9 r2): keyed by
        // (kind, instrument) only — the error text differs between
        // the backtest's step-0 and step-3 computations on the same
        // tick (and across spike ticks), and every distinct text
        // previously minted a fresh receipt.
        let fault_key = format!("{:?}|{}", HaltKind::MarkingOverflow, instrument);
        if !self.halted_faults.insert(fault_key) {
            return None;
        }
        let mut values = BTreeMap::new();
        values.insert("detail".to_string(), detail.clone());
        Some(self.record(
            HaltKind::MarkingOverflow,
            Some(instrument.to_string()),
            None,
            format!("marking-overflow halt for {instrument}: {detail}"),
            values,
            ts,
            None,
        ))
    }

    /// Clear an instrument halt (e.g. a fresh feed arrived and the
    /// operator re-admits the instrument). Halts receipted stay in
    /// the log; clearing is an admission decision, not an erasure.
    pub fn clear_instrument_halt(&mut self, instrument: &str, ts: i64) -> Option<HaltReceipt> {
        // Clearing re-admits the instrument for every fault kind:
        // drop its receipted-fault keys so a later fault receipts again.
        self.halted_faults
            .retain(|k| k.split('|').nth(1) != Some(instrument));
        if self.halted_instruments.remove(instrument) {
            Some(self.record(
                HaltKind::InstrumentHaltCleared,
                Some(instrument.to_string()),
                None,
                format!("instrument halt cleared for {instrument} by operator decision"),
                BTreeMap::new(),
                ts,
                None,
            ))
        } else {
            None
        }
    }

    /// Trip the global kill switch. Receipts the trip.
    pub fn trip_global_kill(&mut self, ts: i64) -> HaltReceipt {
        self.global_kill = true;
        self.record(
            HaltKind::KillSwitchGlobal,
            None,
            None,
            "global kill switch tripped; all strategies halted".to_string(),
            BTreeMap::new(),
            ts,
            None,
        )
    }

    /// Trip one strategy's kill switch. Receipts the trip.
    pub fn trip_strategy_kill(&mut self, strategy_id: &str, ts: i64) -> HaltReceipt {
        self.strategy_kills.insert(strategy_id.to_string());
        self.record(
            HaltKind::KillSwitchStrategy,
            None,
            Some(strategy_id.to_string()),
            format!("per-strategy kill switch tripped for {strategy_id}"),
            BTreeMap::new(),
            ts,
            None,
        )
    }

    /// Trip the stale-data kill switch. Receipts the trip.
    pub fn trip_stale_data_kill(&mut self, ts: i64) -> HaltReceipt {
        self.stale_data_kill = true;
        self.record(
            HaltKind::KillSwitchStaleData,
            None,
            None,
            "stale-data kill switch tripped; all strategies halted".to_string(),
            BTreeMap::new(),
            ts,
            None,
        )
    }

    /// Reset all kill switches (an operator action; the trips stay in
    /// the receipts log). F-3: when anything was tripped the reset
    /// itself is receipted at `ts` naming what was cleared, so every
    /// resume via this path is auditable — including the stale-data
    /// kill tripped by a non-monotonic stream. A no-op reset (nothing
    /// tripped) records nothing and returns `None`.
    pub fn reset_kill_switches(&mut self, ts: i64) -> Option<HaltReceipt> {
        // Backdated reset refused (F-14 r2): `ts` earlier than the
        // last accepted tick clears nothing and receipts nothing —
        // the next regressed tick would otherwise re-trip and
        // churn trip/reset/re-trip receipts, and the audit
        // timestamp must not precede the last tick it resets after.
        if let Some(last_ts) = self.last_ts {
            if ts < last_ts {
                return None;
            }
        }
        let mut cleared: Vec<String> = Vec::new();
        if self.global_kill {
            cleared.push("global".to_string());
        }
        if self.stale_data_kill {
            cleared.push("stale_data".to_string());
        }
        for strategy_id in &self.strategy_kills {
            cleared.push(format!("strategy:{strategy_id}"));
        }
        if cleared.is_empty() {
            return None;
        }
        self.global_kill = false;
        self.strategy_kills.clear();
        self.stale_data_kill = false;
        let mut values = BTreeMap::new();
        values.insert("cleared_kill_switches".to_string(), cleared.join(","));
        Some(self.record(
            HaltKind::KillSwitchesReset,
            None,
            None,
            format!(
                "kill switches reset by operator decision; cleared: {}",
                cleared.join(", ")
            ),
            values,
            ts,
            None,
        ))
    }

    /// Pre-trade gate: every applicable §6 check, in halt-first order.
    /// On success, mints the broker's `ExecutionPermit` — the only
    /// way a permit now comes to exist outside this module's tests.
    ///
    /// Crate-visible only (F-1): this method prices the floor/cap at
    /// `self.modelled_slippage_bps` and trusts the caller-supplied
    /// `current_position`, so it must never be reachable by external
    /// callers — one could otherwise mint a permit under lax
    /// self-chosen inputs (e.g. slippage 0, a fake zero position)
    /// that the real broker-configured checks would fail. External
    /// callers execute only through [`Governor::execute`], which
    /// derives both slippage and position from the broker itself.
    ///
    /// `current_position` is the broker's held quantity for the
    /// intent's instrument; `slippage_tolerance_bps` is the strategy's
    /// stated tolerance for the liquidity floor.
    // Crate-internal gate (F-1): no production caller in the lib build —
    // external callers mint only through Governor::execute (F-2). Retained as the
    // governor's own-slippage gate surface, exercised by this module's
    // fault-injection tests.
    #[allow(dead_code)]
    pub(crate) fn pre_trade(
        &self,
        intent: &OrderIntent,
        execution: &MarketEvent,
        current_position: Decimal,
        slippage_tolerance_bps: u32,
    ) -> Result<ExecutionPermit, OrderRejection> {
        self.pre_trade_with_modelled(
            intent,
            execution,
            current_position,
            slippage_tolerance_bps,
            self.modelled_slippage_bps,
        )
    }

    /// As `pre_trade`, but pricing the floor/cap at an explicitly
    /// supplied modelled slippage. `Governor::execute` passes the
    /// broker's configured slippage (F-2), so the checks always run
    /// at the slippage the fill will actually be priced with.
    fn pre_trade_with_modelled(
        &self,
        intent: &OrderIntent,
        execution: &MarketEvent,
        current_position: Decimal,
        slippage_tolerance_bps: u32,
        modelled_slippage_bps: u32,
    ) -> Result<ExecutionPermit, OrderRejection> {
        let reject = |code: &str, message: String| OrderRejection {
            code: code.to_string(),
            message,
        };
        if self.global_kill {
            return Err(reject(
                "governor_kill_switch_global",
                "global kill switch is tripped; all trading halted".to_string(),
            ));
        }
        if self.stale_data_kill {
            return Err(reject(
                "governor_kill_switch_stale_data",
                "stale-data kill switch is tripped; all trading halted".to_string(),
            ));
        }
        if self.strategy_kills.contains(&intent.strategy_id) {
            return Err(reject(
                "governor_kill_switch_strategy",
                format!("kill switch is tripped for strategy {}", intent.strategy_id),
            ));
        }
        if self.drawdown_latched {
            return Err(reject(
                "governor_drawdown_halt",
                "max-drawdown halt is latched; resume requires an explicit owner reset".to_string(),
            ));
        }
        if self.daily_halted {
            return Err(reject(
                "governor_daily_loss_halt",
                "daily-loss halt is active; strategies resume at the next-day reset".to_string(),
            ));
        }
        if self.halted_instruments.contains(&intent.instrument) {
            return Err(reject(
                "governor_instrument_halt",
                format!(
                    "instrument {} is halted (stale data or source disagreement)",
                    intent.instrument
                ),
            ));
        }
        // A negative held position is not a state the paper book can
        // be in (no shorting): fail closed instead of letting it
        // shrink the projected buy below the cap (F-5).
        if current_position < Decimal::ZERO {
            return Err(reject(
                "governor_invalid_position",
                format!(
                    "current position {current_position} for {} is negative; refusing to mint a permit against impossible book state",
                    intent.instrument
                ),
            ));
        }
        if !intent.quantity.is_positive() {
            return Err(reject(
                "invalid_quantity",
                "order quantity must be positive".to_string(),
            ));
        }
        // Liquidity floor: no fill where the modelled slippage
        // exceeds the strategy's stated tolerance.
        if modelled_slippage_bps > slippage_tolerance_bps {
            return Err(reject(
                "governor_slippage_floor",
                format!(
                    "modelled slippage {}bps exceeds strategy {} tolerance {}bps; liquidity floor forbids the fill",
                    modelled_slippage_bps, intent.strategy_id, slippage_tolerance_bps
                ),
            ));
        }
        // Execution-tick shape + price validity, for buys and sells
        // alike (F-2): the governor fails closed here instead of
        // minting a permit and deferring to the broker.
        if execution.kind != EventKind::PriceTick || execution.instrument != intent.instrument {
            return Err(reject(
                "execution_tick_mismatch",
                format!(
                    "execution event {} is not a price tick for {}",
                    execution.event_id, intent.instrument
                ),
            ));
        }
        let price_data = execution.price.as_ref().ok_or_else(|| {
            reject(
                "execution_tick_mismatch",
                "execution tick carries no price payload".to_string(),
            )
        })?;
        // Broker-mirroring checks before minting (F-8 r2): quote
        // currency and signal lookahead are enforced here too, so a
        // minted permit never fails those broker checks afterwards
        // and minting is not a spurious success signal.
        if price_data.quote != "USD" {
            return Err(reject(
                "unsupported_quote",
                format!(
                    "execution tick {} is quoted in {}, but the paper book is USD",
                    execution.event_id, price_data.quote
                ),
            ));
        }
        if execution.event_ts < intent.signal_ts
            || (execution.event_ts == intent.signal_ts
                && execution.event_id == intent.signal_event_id)
        {
            return Err(reject(
                "execution_before_signal",
                format!(
                    "execution tick {} at {} is not after signal tick {} at {} (no lookahead)",
                    execution.event_id, execution.event_ts, intent.signal_event_id, intent.signal_ts
                ),
            ));
        }
        let raw_price =
            Decimal::parse(&price_data.price).map_err(|e| reject("invalid_price", e))?;
        if !raw_price.is_positive() {
            return Err(reject(
                "invalid_price",
                format!("execution price must be positive, got {raw_price}"),
            ));
        }
        // Position cap (buys only grow a position; a sell can only
        // shrink it toward the cap), enforced on the *filled* value
        // (F-2): the effective price is the raw price moved adversely
        // by the modelled slippage — exactly how the broker prices
        // the fill — so a buy at the raw-price boundary cannot slip
        // past the cap at its actual fill price.
        if intent.side == Side::Buy {
            let projected_qty = current_position
                .checked_add(intent.quantity)
                .map_err(|e| reject("arithmetic", e))?;
            // F-2: price the projection through the broker's own
            // `buy_pricing` helper — the identical adjusted-price /
            // notional arithmetic `execute` will post for the fill —
            // instead of a governor-side copy that can drift from it
            // at a cap boundary.
            let (effective_price, projected_value) =
                PaperBroker::buy_pricing(raw_price, projected_qty, modelled_slippage_bps)
                    .map_err(|e| reject("arithmetic", e))?;
            let cap = self
                .limits
                .position_cap()
                .map_err(|e| reject("arithmetic", e))?;
            if projected_value > cap {
                return Err(reject(
                    "governor_position_cap",
                    format!(
                        "projected position value {projected_value} at the slippage-adjusted price {effective_price} (modelled slippage {}bps) exceeds the {} cap ({}% of the {} paper book)",
                        modelled_slippage_bps, cap, self.limits.max_position_pct_of_book, self.limits.paper_book
                    ),
                ));
            }
        } else if intent.side == Side::Sell {
            // Sell-side mirror (F-8 r2): price through the broker's
            // truncating `sell_pricing` (not buy-ceiling logic) and
            // fail closed when slippage truncates the adjusted
            // price to zero, exactly as the broker will reject.
            let (adjusted, _) =
                PaperBroker::sell_pricing(raw_price, intent.quantity, modelled_slippage_bps)
                    .map_err(|e| reject("arithmetic", e))?;
            if adjusted.is_zero() {
                return Err(reject(
                    "invalid_price",
                    "sell slippage truncates the adjusted price to zero".to_string(),
                ));
            }
        }
        // Bound to this exact intent + execution tick (F-1).
        Ok(ExecutionPermit::from_governor_token(
            GovernorToken::mint(),
            intent,
            execution,
        ))
    }

    /// Governed execution: pre-trade gate, then the broker. This is
    /// the single execution path — the backtest engine and any future
    /// paper session both go through here.
    pub fn execute(
        &mut self,
        broker: &mut PaperBroker,
        intent: &OrderIntent,
        execution: &MarketEvent,
        slippage_tolerance_bps: u32,
    ) -> Result<Fill, OrderRejection> {
        // F-2/F-40: the broker's configured slippage is authoritative
        // — never this governor's constructor copy — so composing a
        // governor modelled at 0 with a high-slippage broker cannot
        // bypass the liquidity floor or the slippage-adjusted cap.
        // This single override feeds both pricing branches of
        // `pre_trade_with_modelled` (buy `buy_pricing` overflow/cap
        // and sell truncation-to-zero alike): a buy that overflows
        // at the broker's slippage is rejected here as `arithmetic`
        // before any permit is minted, never minted-then-rejected
        // by the broker (F-8).
        let permit = self.pre_trade_with_modelled(
            intent,
            execution,
            broker.position_quantity(&intent.instrument),
            slippage_tolerance_bps,
            broker.config().slippage_bps,
        )?;
        broker.execute(&permit, intent, execution)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::broker::{BrokerConfig, PaperBroker};
    use crate::event::PriceData;

    const NOW: i64 = 1_700_000_000; // 2023-11-14T22:13:20Z
    const DAY: i64 = 86_400;

    fn tick(source: &str, instrument: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            source,
            "ethereum",
            instrument,
            ts,
            10_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: None,
            },
            ts,
        )
    }

    fn intent(strategy: &str, side: Side, quantity: &str) -> OrderIntent {
        OrderIntent {
            order_id: "order-1".to_string(),
            strategy_id: strategy.to_string(),
            instrument: "PLUME".to_string(),
            side,
            quantity: Decimal::parse(quantity).unwrap(),
            signal_event_id: "signal".to_string(),
            signal_ts: NOW,
            reason: "test".to_string(),
        }
    }

    fn governor(slippage_bps: u32) -> Governor {
        Governor::new(RiskLimits::embedded().unwrap(), slippage_bps)
    }

    fn expect_reject(result: Result<ExecutionPermit, OrderRejection>) -> OrderRejection {
        match result {
            Ok(_) => panic!("expected a governor rejection, got a permit"),
            Err(e) => e,
        }
    }

    fn dec(text: &str) -> Decimal {
        Decimal::parse(text).unwrap()
    }

    #[test]
    fn limits_come_from_the_config_file() {
        let limits = RiskLimits::embedded().unwrap();
        assert_eq!(limits.paper_book.to_string(), "100000");
        assert_eq!(limits.max_position_pct_of_book, 2);
        assert_eq!(limits.daily_loss_threshold_pct, 2);
        assert_eq!(limits.max_drawdown_threshold_pct, 10);
        assert_eq!(limits.position_cap().unwrap().to_string(), "2000");
        assert_eq!(limits.daily_loss_threshold().unwrap().to_string(), "2000");
    }

    #[test]
    fn fault_stale_feed_halts_and_receipts() {
        let mut gov = governor(5);
        // DIA's freshness bound is 900s; this tick is 5,000s old.
        let stale = tick("dia", "PLUME", "10", NOW - 5_000);
        let fired = gov.check_stale(&[stale], NOW);
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::StaleData);
        assert_eq!(fired[0].instrument.as_deref(), Some("PLUME"));
        assert_eq!(gov.receipts().len(), 1);
        assert!(gov.is_instrument_halted("PLUME"));
        // And the halt actually blocks a trade on that instrument.
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_instrument_halt");
    }

    #[test]
    fn fault_source_disagreement_halts_receipts_and_records_lesson() {
        let mut gov = governor(5);
        // CMC 10.00 vs Pyth 11.00 within the window: 10% > 5% tolerance.
        let events = vec![
            tick("coinmarketcap", "PLUME", "10", NOW),
            tick("pyth_hermes", "PLUME", "11", NOW + 5),
        ];
        let fired = gov.check_disagreement(&events);
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::SourceDisagreement);
        let lesson = fired[0]
            .lesson_candidate
            .as_ref()
            .expect("disagreement must record a lesson candidate");
        assert_eq!(lesson.instrument, "PLUME");
        assert_eq!(lesson.event_ids.len(), 2);
        // Receipt and lesson stamp the later tick completing detection.
        assert_eq!(fired[0].timestamp, NOW + 5);
        assert_eq!(lesson.recorded_ts, NOW + 5);
        assert!(gov.is_instrument_halted("PLUME"));
        assert_eq!(gov.receipts().len(), 1);
    }

    #[test]
    fn fault_daily_loss_halts_receipts_and_next_day_resets() {
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        // Down 2,500 on the day: past the 2,000 (2%) threshold.
        let fired = gov.on_tick(NOW + 60, dec("97500"));
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::DailyLoss);
        assert_eq!(
            fired[0].triggering_values.get("loss").map(String::as_str),
            Some("2500")
        );
        assert!(gov.is_daily_halted());
        let exec = tick("dia", "PLUME", "10", NOW + 70);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_daily_loss_halt");
        // Next-day reset (day boundary from event timestamps): the
        // halt clears and trading resumes.
        assert!(gov.on_tick(NOW + DAY, dec("97500")).is_empty());
        assert!(!gov.is_daily_halted());
        gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100)
            .unwrap();
    }

    #[test]
    fn fault_drawdown_latches_and_only_owner_reset_resumes() {
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        // Peak re-bases at 100,000; a fall to 89,000 is −11% from peak.
        let fired = gov.on_tick(NOW + 60, dec("89000"));
        // The daily-loss halt fires on the same tick (loss 11,000 is
        // past both thresholds); the drawdown receipt is the second.
        assert_eq!(fired.len(), 2);
        assert_eq!(fired[1].kind, HaltKind::MaxDrawdown);
        assert!(gov.is_drawdown_latched());
        // Next day does NOT clear the latch.
        assert!(gov.on_tick(NOW + DAY, dec("89000")).is_empty());
        assert!(gov.is_drawdown_latched());
        // Recovery does NOT clear the latch either.
        assert!(gov.on_tick(NOW + DAY + 60, dec("100000")).is_empty());
        assert!(gov.is_drawdown_latched());
        let exec = tick("dia", "PLUME", "10", NOW + DAY + 70);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_drawdown_halt");
        // The explicit owner reset is the only resume path — and it
        // receipts itself (3 receipts total: daily-loss + drawdown + reset).
        let reset = gov.owner_reset_drawdown("owner-1", NOW + DAY + 80).unwrap();
        assert_eq!(reset.kind, HaltKind::DrawdownReset);
        assert!(!gov.is_drawdown_latched());
        assert_eq!(gov.receipts().len(), 3);
        gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100)
            .unwrap();
    }

    #[test]
    fn fault_position_cap_rejects_oversized_order() {
        // 0bps modelled slippage: the boundary below is the raw-price
        // boundary (the slippage-adjusted cap is tested separately).
        let gov = governor(0);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        // 201 units × 10 = 2,010 > the 2,000 cap (2% of 100,000).
        let err = expect_reject(gov.pre_trade(
            &intent("s1", Side::Buy, "201"),
            &exec,
            Decimal::ZERO,
            100,
        ));
        assert_eq!(err.code, "governor_position_cap");
        // Exactly at the cap is admitted; an existing position counts.
        gov.pre_trade(&intent("s1", Side::Buy, "200"), &exec, Decimal::ZERO, 100)
            .unwrap();
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "1"), &exec, dec("200"), 100));
        assert_eq!(err.code, "governor_position_cap");
        // A sell only shrinks a position: never cap-rejected.
        gov.pre_trade(&intent("s1", Side::Sell, "201"), &exec, dec("201"), 100)
            .unwrap();
    }

    #[test]
    fn fault_slippage_floor_rejects_when_modelled_exceeds_tolerance() {
        let gov = governor(50); // modelled slippage 50bps
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 10));
        assert_eq!(err.code, "governor_slippage_floor");
        // Tolerance at the modelled slippage admits the fill.
        gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 50)
            .unwrap();
    }

    #[test]
    fn fault_global_kill_switch_halts_all_and_receipts() {
        let mut gov = governor(5);
        let receipt = gov.trip_global_kill(NOW);
        assert_eq!(receipt.kind, HaltKind::KillSwitchGlobal);
        assert_eq!(gov.receipts().len(), 1);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_kill_switch_global");
        let reset = gov.reset_kill_switches(NOW + 20).unwrap();
        assert_eq!(reset.kind, HaltKind::KillSwitchesReset);
        assert_eq!(reset.timestamp, NOW + 20);
        assert_eq!(
            reset.triggering_values.get("cleared_kill_switches").map(String::as_str),
            Some("global")
        );
        assert_eq!(gov.receipts().len(), 2);
        gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100)
            .unwrap();
    }

    #[test]
    fn fault_per_strategy_kill_switch_halts_only_that_strategy() {
        let mut gov = governor(5);
        let receipt = gov.trip_strategy_kill("rogue", NOW);
        assert_eq!(receipt.kind, HaltKind::KillSwitchStrategy);
        assert_eq!(receipt.strategy_id.as_deref(), Some("rogue"));
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err = expect_reject(gov.pre_trade(
            &intent("rogue", Side::Buy, "10"),
            &exec,
            Decimal::ZERO,
            100,
        ));
        assert_eq!(err.code, "governor_kill_switch_strategy");
        // Another strategy is untouched.
        gov.pre_trade(
            &intent("honest", Side::Buy, "10"),
            &exec,
            Decimal::ZERO,
            100,
        )
        .unwrap();
    }

    #[test]
    fn fault_stale_data_kill_switch_halts_and_receipts() {
        let mut gov = governor(5);
        let receipt = gov.trip_stale_data_kill(NOW);
        assert_eq!(receipt.kind, HaltKind::KillSwitchStaleData);
        assert_eq!(gov.receipts().len(), 1);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err =
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_kill_switch_stale_data");
    }

    #[test]
    fn governed_execution_fills_through_the_broker() {
        let mut gov = governor(5);
        let mut broker = PaperBroker::new(
            BrokerConfig {
                fee_bps: 10,
                slippage_bps: 5,
            },
            dec("100000"),
        )
        .unwrap();
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let mut order = intent("s1", Side::Buy, "100");
        order.signal_ts = NOW;
        let fill = gov.execute(&mut broker, &order, &exec, 5).unwrap();
        assert_eq!(fill.position_after.to_string(), "100");
        assert_eq!(broker.ledger().trial_balance().unwrap(), Decimal::ZERO);
    }

    #[test]
    fn f2_non_positive_price_is_rejected_by_governor() {
        let gov = governor(5);
        for price in ["0", "-1"] {
            let exec = tick("dia", "PLUME", price, NOW + 10);
            let err = expect_reject(gov.pre_trade(
                &intent("s1", Side::Buy, "10"),
                &exec,
                Decimal::ZERO,
                100,
            ));
            assert_eq!(err.code, "invalid_price");
        }
    }

    #[test]
    fn f6_negative_or_huge_limits_are_rejected() {
        let bad = RISK_LIMITS_JSON.replace("\"max_position_pct_of_book\":2", "\"max_position_pct_of_book\":-2");
        assert!(RiskLimits::from_json(&bad).is_err());
        let bad = RISK_LIMITS_JSON.replace("\"threshold_pct_of_book\":-2", "\"threshold_pct_of_book\":2");
        assert!(RiskLimits::from_json(&bad).is_err());
        let bad = RISK_LIMITS_JSON.replace("\"max_position_pct_of_book\":2", "\"max_position_pct_of_book\":50000000");
        assert!(RiskLimits::from_json(&bad).is_err());
    }

    #[test]
    fn f2_position_cap_uses_slippage_adjusted_fill_value() {
        let gov = governor(50); // modelled 50bps: effective price 10.05
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        // 200 x 10.05 = 2010 > 2000 cap, though raw value is at the cap.
        let err = expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "200"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_position_cap");
        // 199 x 10.05 = 1999.95 <= cap.
        gov.pre_trade(&intent("s1", Side::Buy, "199"), &exec, Decimal::ZERO, 100).unwrap();
    }

    #[test]
    fn f3_repeated_fault_checks_do_not_duplicate_receipts() {
        let mut gov = governor(5);
        let stale = tick("dia", "PLUME", "10", NOW - 5_000);
        assert_eq!(gov.check_stale(std::slice::from_ref(&stale), NOW).len(), 1);
        assert!(gov.check_stale(std::slice::from_ref(&stale), NOW).is_empty());
        // Same stale tick at a later now_ts: detail embeds age/now_ts,
        // so dedup must key on event_ids, not detail.
        assert!(gov.check_stale(std::slice::from_ref(&stale), NOW + 60).is_empty());
        assert_eq!(gov.receipts().len(), 1);
        let mut gov = governor(5);
        let events = vec![tick("coinmarketcap", "PLUME", "10", NOW), tick("pyth_hermes", "PLUME", "11", NOW + 5)];
        assert_eq!(gov.check_disagreement(&events).len(), 1);
        assert!(gov.check_disagreement(&events).is_empty());
        assert_eq!(gov.receipts().len(), 1);
    }

    #[test]
    fn f4_exponent_amount_parses_exactly_without_f64() {
        let text = RISK_LIMITS_JSON.replace("\"amount\":100000", "\"amount\":123456789012345678e-3");
        let limits = RiskLimits::from_json(&text).unwrap();
        assert_eq!(limits.paper_book.to_string(), "123456789012345.678");
        let text = RISK_LIMITS_JSON.replace("\"amount\":100000", "\"amount\":1e999999999");
        assert!(RiskLimits::from_json(&text).is_err());
    }

    #[test]
    fn f5_earlier_day_tick_halts_instead_of_being_ignored() {
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        let fired = gov.on_tick(NOW - DAY, dec("90000"));
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::NonMonotonicStream);
        // Already halted: a repeat adds no receipt, and trading is blocked.
        assert!(gov.on_tick(NOW - DAY, dec("90000")).is_empty());
        assert_eq!(gov.receipts().len(), 1);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err = expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, Decimal::ZERO, 100));
        assert_eq!(err.code, "governor_kill_switch_stale_data");
    }

    #[test]
    fn f4_same_day_regression_halts_without_overwriting_state() {
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        let fired = gov.on_tick(NOW - 60, dec("90000"));
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::NonMonotonicStream);
        // The regressed tick moved nothing: after the receipted kill
        // reset, a fall to 97,500 is still measured from the 100,000
        // day start (daily-loss fires), not from the regressed 90,000.
        let reset = gov.reset_kill_switches(NOW + 30).unwrap();
        assert_eq!(reset.kind, HaltKind::KillSwitchesReset);
        assert_eq!(reset.timestamp, NOW + 30);
        let fired = gov.on_tick(NOW + 60, dec("97500"));
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::DailyLoss);
    }

    #[test]
    fn f2_execute_prices_checks_at_broker_configured_slippage() {
        // Governor modelled at 0, broker at 50bps: the floor and the
        // slippage-adjusted cap must run at the broker's 50bps.
        let mut gov = governor(0);
        let mut broker = PaperBroker::new(
            BrokerConfig { fee_bps: 0, slippage_bps: 50 },
            dec("100000"),
        )
        .unwrap();
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err = gov
            .execute(&mut broker, &intent("s1", Side::Buy, "10"), &exec, 10)
            .unwrap_err();
        assert_eq!(err.code, "governor_slippage_floor");
        // Tolerance 100 passes the broker-50 floor, but 200 x 10.05
        // exceeds the 2,000 cap at the broker's slippage.
        let err = gov
            .execute(&mut broker, &intent("s1", Side::Buy, "200"), &exec, 100)
            .unwrap_err();
        assert_eq!(err.code, "governor_position_cap");
    }

    #[test]
    fn f40_execute_prices_buy_overflow_at_broker_slippage() {
        // F-40 buy-side twin of the F-31 sell mirror: governor
        // modelled at 0, broker at 9999bps. At 0bps the pricing
        // below succeeds (1e10 x 1e10 = 1e20) and would fail only
        // the position cap; at the broker's 9999bps the adjusted
        // notional (1.9999e20) overflows i128. `execute` must price
        // the buy branch at the broker's slippage too and reject
        // `arithmetic` pre-mint (F-8) — a sell-only override would
        // surface `governor_position_cap` here instead.
        let mut gov = governor(0);
        let mut broker = PaperBroker::new(
            BrokerConfig { fee_bps: 0, slippage_bps: 9999 },
            dec("100000"),
        )
        .unwrap();
        let exec = tick("dia", "PLUME", "10000000000", NOW + 10);
        let err = gov
            .execute(
                &mut broker,
                &intent("s1", Side::Buy, "10000000000"),
                &exec,
                10_000,
            )
            .unwrap_err();
        assert_eq!(err.code, "arithmetic");
        assert_eq!(broker.cash(), dec("100000"));
        assert_eq!(broker.position_quantity("PLUME"), Decimal::ZERO);
    }

    #[test]
    fn f5_negative_current_position_mints_no_permit() {
        let gov = governor(5);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        let err = expect_reject(
            gov.pre_trade(&intent("s1", Side::Buy, "10"), &exec, dec("-1"), 100),
        );
        assert_eq!(err.code, "governor_invalid_position");
    }

    #[test]
    fn f3_disagreement_after_stale_still_receipts_with_lesson() {
        let mut gov = governor(5);
        let stale = tick("dia", "PLUME", "10", NOW - 5_000);
        assert_eq!(gov.check_stale(std::slice::from_ref(&stale), NOW).len(), 1);
        let events = vec![
            tick("coinmarketcap", "PLUME", "10", NOW),
            tick("pyth_hermes", "PLUME", "11", NOW + 5),
        ];
        let fired = gov.check_disagreement(&events);
        assert_eq!(fired.len(), 1);
        assert_eq!(fired[0].kind, HaltKind::SourceDisagreement);
        assert!(fired[0].lesson_candidate.is_some());
        assert_eq!(gov.receipts().len(), 2);
        // Re-checking the identical disagreement stays silent.
        assert!(gov.check_disagreement(&events).is_empty());
        assert_eq!(gov.receipts().len(), 2);
    }

    #[test]
    fn f4_integer_fields_reject_float_spellings_and_parse_large_exactly() {
        // F-20: float spellings rejected outright (f64 already
        // rounded them); plain integer spellings parse exactly.
        for spelling in ["2.0", "2e0", "9007199254740993.0"] {
            let bad = RISK_LIMITS_JSON.replace(
                "\"max_position_pct_of_book\":2",
                &format!("\"max_position_pct_of_book\":{spelling}"),
            );
            assert!(RiskLimits::from_json(&bad).is_err(), "spelling {spelling}");
        }
        // F-18: amount recovery follows paper_book.amount in the
        // parsed structure (last duplicate wins), not the first
        // "amount" text anywhere (earlier objects / string literals).
        let text = RISK_LIMITS_JSON.replacen(
            "{",
            "{\"other\":{\"amount\":999},\"note\":\"\\\"amount\\\":888\",",
            1,
        );
        assert_eq!(RiskLimits::from_json(&text).unwrap().paper_book.to_string(), "100000");
        let text = RISK_LIMITS_JSON.replace("\"amount\":100000", "\"amount\":999,\"amount\":100000");
        assert_eq!(RiskLimits::from_json(&text).unwrap().paper_book.to_string(), "100000");
        // F-25: an earlier duplicate with an unusable value (non-number
        // leaf, non-object intermediate) must not shadow the later
        // duplicate's exact raw token.
        let text = RISK_LIMITS_JSON.replace(
            "\"amount\":100000",
            "\"amount\":\"x\",\"amount\":123456789012345678e-3",
        );
        assert_eq!(
            RiskLimits::from_json(&text).unwrap().paper_book.to_string(),
            "123456789012345.678"
        );
        let text = RISK_LIMITS_JSON.replacen("{", "{\"paper_book\":123,", 1).replace(
            "\"amount\":100000",
            "\"amount\":123456789012345678e-3",
        );
        assert_eq!(
            RiskLimits::from_json(&text).unwrap().paper_book.to_string(),
            "123456789012345.678"
        );
        let bad = RISK_LIMITS_JSON.replace(
            "\"max_position_pct_of_book\":2",
            "\"max_position_pct_of_book\":2.5",
        );
        assert!(RiskLimits::from_json(&bad).is_err());
        let limits = RiskLimits::from_json(
            &RISK_LIMITS_JSON.replace(
                "\"window_secs\":300",
                "\"window_secs\":9007199254740993",
            ),
        )
        .unwrap();
        assert_eq!(limits.disagreement_window_secs(), 9007199254740993);
    }

    #[test]
    fn f2_shared_buy_pricing_ceils_at_the_cap_boundary() {
        // 1bp on 19e-18: truncating adjusted price 19e-18 (projected
        // 1995, admitted) vs the broker's ceiling 20e-18 (projected
        // 2100 > 2000 cap, rejected) — governor must match the broker.
        let gov = governor(1);
        let exec = tick("dia", "PLUME", "0.000000000000000019", NOW + 10);
        let err = expect_reject(
            gov.pre_trade(&intent("s1", Side::Buy, "105000000000000000000"), &exec, Decimal::ZERO, 100),
        );
        assert_eq!(err.code, "governor_position_cap");
    }

    #[test]
    fn f6_owner_reset_clears_drawdown_only_and_names_owner() {
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        assert_eq!(gov.on_tick(NOW + 60, dec("89000")).len(), 2);
        assert!(gov.is_drawdown_latched() && gov.is_daily_halted());
        // Empty owner identity: refused, latch intact.
        assert!(gov.owner_reset_drawdown("", NOW + DAY).is_none());
        assert!(gov.is_drawdown_latched());
        // Next-day owner reset clears the latch but NOT the daily
        // halt, and its receipt says exactly that.
        let reset = gov.owner_reset_drawdown("owner-1", NOW + DAY).unwrap();
        assert!(!gov.is_drawdown_latched());
        assert!(gov.is_daily_halted());
        assert_eq!(
            reset.triggering_values.get("owner").map(String::as_str),
            Some("owner-1")
        );
        assert_eq!(
            reset.triggering_values.get("daily_halted_at_reset").map(String::as_str),
            Some("true")
        );
        assert!(reset.detail.contains("daily-loss halt untouched"), "got: {}", reset.detail);
    }

    #[test]
    fn r1_disagreement_receipts_once_per_halt_episode() {
        let mut gov = governor(5);
        let first = vec![
            tick("coinmarketcap", "PLUME", "10", NOW),
            tick("pyth_hermes", "PLUME", "11", NOW + 5),
        ];
        assert_eq!(gov.check_disagreement(&first).len(), 1);
        let sustained = vec![
            tick("coinmarketcap", "PLUME", "10", NOW + 10),
            tick("pyth_hermes", "PLUME", "11", NOW + 15),
        ];
        assert!(gov.check_disagreement(&sustained).is_empty());
        let sustained2 = vec![
            tick("coinmarketcap", "PLUME", "10", NOW + 20),
            tick("pyth_hermes", "PLUME", "12", NOW + 25),
        ];
        assert!(gov.check_disagreement(&sustained2).is_empty());
        assert_eq!(gov.receipts().len(), 1);
        assert!(gov.clear_instrument_halt("PLUME", NOW + 30).is_some());
        assert_eq!(gov.check_disagreement(&sustained2).len(), 1);
        assert_eq!(
            gov.receipts()
                .iter()
                .filter(|r| r.kind == HaltKind::SourceDisagreement)
                .count(),
            2
        );
    }

    #[test]
    fn r1_deserialize_cannot_bypass_limit_validation() {
        for bad in [
            r#"{"paper_book":"-100000","max_position_pct_of_book":2,"daily_loss_threshold_pct":2,"max_drawdown_threshold_pct":10,"disagreement_tolerance_bps":500,"disagreement_window_secs":300}"#,
            r#"{"paper_book":"100000","max_position_pct_of_book":101,"daily_loss_threshold_pct":2,"max_drawdown_threshold_pct":10,"disagreement_tolerance_bps":500,"disagreement_window_secs":300}"#,
            r#"{"paper_book":"100000","max_position_pct_of_book":0,"daily_loss_threshold_pct":2,"max_drawdown_threshold_pct":10,"disagreement_tolerance_bps":500,"disagreement_window_secs":300}"#,
            r#"{"paper_book":"100000","max_position_pct_of_book":2,"daily_loss_threshold_pct":2,"max_drawdown_threshold_pct":10,"disagreement_tolerance_bps":10001,"disagreement_window_secs":300}"#,
            r#"{"paper_book":"100000","max_position_pct_of_book":2,"daily_loss_threshold_pct":2,"max_drawdown_threshold_pct":10,"disagreement_tolerance_bps":500,"disagreement_window_secs":0}"#,
        ] {
            assert!(
                serde_json::from_str::<RiskLimits>(bad).is_err(),
                "expected rejection: {bad}"
            );
        }
        let limits = RiskLimits::embedded().unwrap();
        let round_tripped: RiskLimits =
            serde_json::from_str(&serde_json::to_string(&limits).unwrap()).unwrap();
        assert_eq!(round_tripped, limits);
        let from_config: RiskLimits = serde_json::from_str(RISK_LIMITS_JSON).unwrap();
        assert_eq!(from_config, limits);
        let bad_config = RISK_LIMITS_JSON.replace(
            "\"max_position_pct_of_book\":2",
            "\"max_position_pct_of_book\":101",
        );
        assert!(serde_json::from_str::<RiskLimits>(&bad_config).is_err());
    }

    #[test]
    fn r1_tick_limit_arithmetic_failure_halts_and_receipts() {
        let mut gov = governor(5);
        let huge = dec("100000000000000000000");
        assert!(gov.on_tick(NOW, huge).is_empty());
        let fired = gov.on_tick(NOW + 60, dec("-100000000000000000000"));
        assert_eq!(fired.len(), 2);
        assert_eq!(fired[0].kind, HaltKind::DailyLoss);
        assert_eq!(fired[1].kind, HaltKind::MaxDrawdown);
        assert!(fired[0].detail.contains("failing closed"));
        assert!(fired[1].detail.contains("failing closed"));
        assert!(gov.is_daily_halted() && gov.is_drawdown_latched());
        let exec = tick("dia", "PLUME", "10", NOW + 70);
        let err = expect_reject(gov.pre_trade(
            &intent("s1", Side::Buy, "10"),
            &exec,
            Decimal::ZERO,
            100,
        ));
        assert_eq!(err.code, "governor_drawdown_halt");
    }

    #[test]
    fn r2_stale_and_marking_overflow_receipt_once_per_episode() {
        // F-15: successive stale ticks (new event ids) receipt once.
        let mut gov = governor(5);
        let s1 = tick("dia", "PLUME", "10", NOW - 5_000);
        let mut s2 = tick("dia", "PLUME", "10", NOW - 4_900);
        s2.event_id = "stale-2".to_string();
        assert_eq!(gov.check_stale(std::slice::from_ref(&s1), NOW).len(), 1);
        assert!(gov.check_stale(std::slice::from_ref(&s2), NOW + 60).is_empty());
        assert_eq!(gov.receipts().len(), 1);
        // F-9: distinct overflow detail texts receipt once.
        assert!(gov.record_marking_overflow("PLUME", NOW, "overflow A".into()).is_some());
        assert!(gov.record_marking_overflow("PLUME", NOW + 1, "overflow B".into()).is_none());
    }

    #[test]
    fn r2_backdated_resets_are_refused() {
        // F-14: reset ts earlier than last tick clears nothing.
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        assert_eq!(gov.on_tick(NOW + 60, dec("97000")).len(), 1); // daily halt
        gov.trip_global_kill(NOW + 60);
        assert!(gov.reset_kill_switches(NOW + 30).is_none());
        assert!(gov.reset_kill_switches(NOW + 70).is_some());
        // Drawdown latch: same-day earlier owner reset refused.
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        assert_eq!(gov.on_tick(NOW + 60, dec("89000")).len(), 2);
        assert!(gov.owner_reset_drawdown("owner-1", NOW + 30).is_none());
        assert!(gov.is_drawdown_latched());
        assert!(gov.owner_reset_drawdown("owner-1", NOW + 70).is_some());
    }

    #[test]
    fn r2_governor_mirrors_broker_checks_before_minting() {
        // F-8: quote + lookahead + sell truncation fail closed.
        let gov = governor(5);
        let mut eur = tick("dia", "PLUME", "10", NOW + 10);
        eur.price.as_mut().unwrap().quote = "EUR".to_string();
        assert_eq!(
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &eur, Decimal::ZERO, 100)).code,
            "unsupported_quote"
        );
        let early = tick("dia", "PLUME", "10", NOW - 10);
        assert_eq!(
            expect_reject(gov.pre_trade(&intent("s1", Side::Buy, "10"), &early, Decimal::ZERO, 100)).code,
            "execution_before_signal"
        );
        let gov = governor(9999);
        let tiny = tick("dia", "PLUME", "0.000000000000000001", NOW + 10);
        assert_eq!(
            expect_reject(gov.pre_trade(&intent("s1", Side::Sell, "10"), &tiny, dec("10"), 10_000)).code,
            "invalid_price"
        );
    }

    #[test]
    fn r4_reset_floor_execute_mirror_and_episode_receipts() {
        // F-36: a stale receipt at NOW+5000 raises the reset floor
        // past the last on_tick (NOW).
        let mut gov = governor(5);
        assert!(gov.on_tick(NOW, dec("100000")).is_empty());
        gov.trip_global_kill(NOW);
        let stale = tick("dia", "PLUME", "10", NOW - 5_000);
        assert_eq!(gov.check_stale(std::slice::from_ref(&stale), NOW + 5_000).len(), 1);
        assert!(gov.reset_kill_switches(NOW + 10).is_none());
        assert!(gov.reset_kill_switches(NOW + 5_000).is_some());
        // F-37: clear drops the (kind, instrument) fault key, so the
        // next stale episode receipts again.
        assert!(gov.clear_instrument_halt("PLUME", NOW + 5_001).is_some());
        assert_eq!(gov.check_stale(std::slice::from_ref(&stale), NOW + 5_002).len(), 1);
        // F-31: execute prices the sell mirror at the broker's
        // slippage (9999), not the governor's modelled 0.
        let mut gov = governor(0);
        let mut broker = PaperBroker::new(
            BrokerConfig { fee_bps: 0, slippage_bps: 9999 },
            dec("100000"),
        )
        .unwrap();
        let tiny = tick("dia", "PLUME", "0.000000000000000001", NOW + 10);
        assert_eq!(
            gov.execute(&mut broker, &intent("s1", Side::Sell, "10"), &tiny, 10_000)
                .unwrap_err()
                .code,
            "invalid_price"
        );
        // F-34: modelled slippage above 10000 fails closed (arithmetic).
        let gov = governor(10_001);
        let exec = tick("dia", "PLUME", "10", NOW + 10);
        assert_eq!(
            expect_reject(gov.pre_trade(&intent("s1", Side::Sell, "10"), &exec, dec("10"), 20_000)).code,
            "arithmetic"
        );
        // F-35: same-ts distinct-id execution is admitted by governor
        // and broker alike (no seq/tuple ordering divergence).
        let gov = governor(5);
        let same_ts = tick("dia", "PLUME", "10", NOW);
        gov.pre_trade(&intent("s1", Side::Buy, "10"), &same_ts, Decimal::ZERO, 100)
            .unwrap();
    }
}
