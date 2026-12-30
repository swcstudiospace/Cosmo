//! Exact decimal arithmetic for paper-trading quantities and prices.
//!
//! Market prices arrive as decimal strings (W1 schema law: never floats).
//! W2 therefore does its arithmetic on a fixed-point decimal with 18
//! fractional digits, backed by `i128` and checked operations. Every
//! failure is an error, never a wrap or a panic: a number that cannot be
//! represented exactly at 18 fractional digits does not trade, even on
//! paper.

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::fmt;

pub const SCALE_DIGITS: u32 = 18;
const SCALE: i128 = 1_000_000_000_000_000_000;

/// A decimal value stored as an integer count of 10^-18 units.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct Decimal(i128);

impl Decimal {
    pub const ZERO: Decimal = Decimal(0);

    /// One scaled unit (10^-18): the smallest representable increment.
    pub const ONE_UNIT: Decimal = Decimal(1);

    pub fn from_i64(value: i64) -> Decimal {
        Decimal((value as i128) * SCALE)
    }

    /// Parse a plain decimal string (`-123`, `0.0088`, `42.5`). Rejects
    /// exponent notation, empty digit runs, and more than 18 fractional
    /// digits — the stored form must be exact.
    ///
    /// Only the `Display` normal form is accepted (F-9): optional `-`,
    /// digits with no leading zero beyond a single `0`, and an optional
    /// `.` followed by digits not ending in `0`. No whitespace, `+`,
    /// bare fractions (`.5`), trailing dot (`1.`), or negative zero.
    /// `parse` is also the serde wire deserializer, so accepting
    /// multiple spellings would let untrusted archives encode one
    /// value many ways while hashing differently.
    pub fn parse(text: &str) -> Result<Decimal, String> {
        if text.is_empty() {
            return Err("decimal is empty".to_string());
        }
        let (negative, unsigned) = match text.strip_prefix('-') {
            Some(rest) => (true, rest),
            None => (false, text),
        };
        let mut parts = unsigned.splitn(2, '.');
        let int_part = parts.next().unwrap_or("");
        let frac_part = parts.next().unwrap_or("");
        let has_dot = unsigned.contains('.');
        if int_part.is_empty()
            || (has_dot && frac_part.is_empty())
            || (int_part.len() > 1 && int_part.starts_with('0'))
            || (!frac_part.is_empty() && frac_part.ends_with('0'))
        {
            return Err(format!("invalid decimal: {text:?}"));
        }
        if !int_part.chars().all(|c| c.is_ascii_digit())
            || !frac_part.chars().all(|c| c.is_ascii_digit())
        {
            return Err(format!("invalid decimal: {text:?}"));
        }
        if frac_part.len() > SCALE_DIGITS as usize {
            return Err(format!(
                "decimal has more than {SCALE_DIGITS} fractional digits: {text:?}"
            ));
        }
        // Accumulate the magnitude unsigned: the scaled value i128::MIN
        // (magnitude 2^127), which Display can emit, overflows a positive
        // i128 before negation, so signed accumulation rejects it.
        let int_value: u128 = if int_part.is_empty() {
            0
        } else {
            int_part
                .parse()
                .map_err(|_| format!("decimal integer part out of range: {text:?}"))?
        };
        let mut frac_value: u128 = 0;
        for ch in frac_part.chars() {
            frac_value = frac_value * 10 + (ch as u128 - '0' as u128);
        }
        for _ in frac_part.len()..SCALE_DIGITS as usize {
            frac_value *= 10;
        }
        let magnitude = (int_value)
            .checked_mul(SCALE as u128)
            .and_then(|v| v.checked_add(frac_value))
            .ok_or_else(|| format!("decimal out of range: {text:?}"))?;
        let limit = if negative {
            1u128 << 127
        } else {
            i128::MAX as u128
        };
        if magnitude > limit {
            return Err(format!("decimal out of range: {text:?}"));
        }
        if negative && magnitude == 0 {
            return Err(format!("invalid decimal: {text:?}"));
        }
        if negative && magnitude == (1u128 << 127) {
            return Ok(Decimal(i128::MIN));
        }
        let scaled = magnitude as i128;
        Ok(Decimal(if negative { -scaled } else { scaled }))
    }

    pub fn is_zero(&self) -> bool {
        self.0 == 0
    }

    pub fn is_positive(&self) -> bool {
        self.0 > 0
    }

    pub fn checked_add(self, other: Decimal) -> Result<Decimal, String> {
        self.0
            .checked_add(other.0)
            .map(Decimal)
            .ok_or_else(|| "decimal addition overflow".to_string())
    }

    pub fn checked_sub(self, other: Decimal) -> Result<Decimal, String> {
        self.0
            .checked_sub(other.0)
            .map(Decimal)
            .ok_or_else(|| "decimal subtraction overflow".to_string())
    }

    /// Multiply two decimals, truncating toward zero beyond 18 fractional
    /// digits (deterministic; the truncation is part of the spec).
    ///
    /// Rounding policy for the whole crate: plain multiplication and
    /// ratios truncate toward zero (exactness first — a product is a
    /// measurement, not a charge). Everything that moves money against
    /// the strategy rounds adverse: fees use `Decimal::mul_bps_ceil`,
    /// cost-basis removal uses `Decimal::proportional_ceil`, buy-side
    /// slippage and notional use the `_ceil` variants, sell-side
    /// slippage/notional truncate toward zero (a floor for the positive
    /// prices this crate trades), and average cost / SMA use ceiling
    /// variants — so costs always round against the strategy and a
    /// backtest can never overstate its economics by truncation.
    pub fn checked_mul(self, other: Decimal) -> Result<Decimal, String> {
        mul_div(self.0, other.0, SCALE)
            .map(Decimal)
            .ok_or_else(|| "decimal multiplication overflow".to_string())
    }

    /// `checked_mul` rounded up (ceiling). The broker prices buy
    /// notionals with this variant, so a buy cost never truncates down
    /// in the strategy's favour.
    pub fn checked_mul_ceil(self, other: Decimal) -> Result<Decimal, String> {
        mul_div_ceil(self.0, other.0, SCALE)
            .map(Decimal)
            .ok_or_else(|| "decimal multiplication overflow".to_string())
    }

    /// Multiply by a basis-point fraction: `self * bps / 10_000`.
    pub fn mul_bps(self, bps: u32) -> Result<Decimal, String> {
        mul_div(self.0, bps as i128, 10_000)
            .map(Decimal)
            .ok_or_else(|| "decimal bps multiplication overflow".to_string())
    }

    /// `self * bps / 10_000` rounded up (ceiling). The broker charges
    /// fees with this variant, so a fee never truncates away to zero
    /// on a small trade.
    pub fn mul_bps_ceil(self, bps: u32) -> Result<Decimal, String> {
        mul_div_ceil(self.0, bps as i128, 10_000)
            .map(Decimal)
            .ok_or_else(|| "decimal bps multiplication overflow".to_string())
    }

    /// Multiply by the exact ratio `numerator / denominator`.
    pub fn mul_ratio(self, numerator: u32, denominator: u32) -> Result<Decimal, String> {
        if denominator == 0 {
            return Err("decimal ratio with zero denominator".to_string());
        }
        mul_div(self.0, numerator as i128, denominator as i128)
            .map(Decimal)
            .ok_or_else(|| "decimal ratio multiplication overflow".to_string())
    }

    /// `mul_ratio` rounded up (ceiling). The broker adjusts buy
    /// prices for slippage with this variant, so the adjustment never
    /// rounds a buy cost down.
    pub fn mul_ratio_ceil(self, numerator: u32, denominator: u32) -> Result<Decimal, String> {
        if denominator == 0 {
            return Err("decimal ratio with zero denominator".to_string());
        }
        mul_div_ceil(self.0, numerator as i128, denominator as i128)
            .map(Decimal)
            .ok_or_else(|| "decimal ratio multiplication overflow".to_string())
    }

    /// Divide by a whole number (moving averages, proportional costs).
    pub fn div_u64(self, divisor: u64) -> Result<Decimal, String> {
        if divisor == 0 {
            return Err("decimal division by zero".to_string());
        }
        Ok(Decimal(self.0 / divisor as i128))
    }

    /// `div_u64` rounded up (ceiling). Moving averages and average
    /// cost use this variant so their divisions never truncate a cost
    /// in the strategy's favour.
    pub fn div_u64_ceil(self, divisor: u64) -> Result<Decimal, String> {
        if divisor == 0 {
            return Err("decimal division by zero".to_string());
        }
        mul_div_ceil(self.0, 1, divisor as i128)
            .map(Decimal)
            .ok_or_else(|| "decimal division overflow".to_string())
    }

    /// `total * part / whole` with the division applied to the scaled
    /// integers, so proportional cost-basis removal stays exact.
    pub fn proportional(total: Decimal, part: Decimal, whole: Decimal) -> Result<Decimal, String> {
        if whole.0 == 0 {
            return Err("proportional share of a zero whole".to_string());
        }
        mul_div(total.0, part.0, whole.0)
            .map(Decimal)
            .ok_or_else(|| "decimal proportional overflow".to_string())
    }

    /// `Decimal::proportional` rounded up (ceiling). The broker
    /// removes cost basis with this variant, so a partial sell never
    /// leaves cost behind that truncation would have erased — realised
    /// PnL is never overstated by rounding.
    pub fn proportional_ceil(
        total: Decimal,
        part: Decimal,
        whole: Decimal,
    ) -> Result<Decimal, String> {
        if whole.0 == 0 {
            return Err("proportional share of a zero whole".to_string());
        }
        mul_div_ceil(total.0, part.0, whole.0)
            .map(Decimal)
            .ok_or_else(|| "decimal proportional overflow".to_string())
    }
}

/// Exact `a * b / d` (truncating toward zero) with a 256-bit intermediate.
///
/// Scaled-integer multiplication overflows `i128` long before the
/// *result* does (a 10.0 price times a 1,000 quantity is a 10^40
/// intermediate for a 10^22 result), so the product is formed in 256
/// bits and divided bit-by-bit. Returns `None` on a zero divisor, a
/// divisor too large for the divider, or a quotient outside `i128`.
fn mul_div_rem(a: i128, b: i128, d: i128) -> Option<(i128, bool)> {
    if d == 0 {
        return None;
    }
    let negative = ((a < 0) != (b < 0)) != (d < 0);
    let divisor = d.unsigned_abs();
    if divisor > (1u128 << 127) {
        return None;
    }
    // 256-bit product of the magnitudes, as (high, low) u128 halves.
    let (a_lo, a_hi) = (a.unsigned_abs() as u64 as u128, a.unsigned_abs() >> 64);
    let (b_lo, b_hi) = (b.unsigned_abs() as u64 as u128, b.unsigned_abs() >> 64);
    let mut low: u128 = a_lo * b_lo;
    let mut high: u128 = a_hi * b_hi;
    for term in [a_lo * b_hi, a_hi * b_lo] {
        let (new_low, carry) = low.overflowing_add(term << 64);
        low = new_low;
        high = high.checked_add((term >> 64) + carry as u128)?;
    }
    // Bit-by-bit long division of the 256-bit product by the divisor.
    let mut remainder: u128 = 0;
    let mut quotient: u128 = 0;
    let mut quotient_overflow = false;
    for bit in (0..256usize).rev() {
        let dividend_bit = if bit >= 128 {
            (high >> (bit - 128)) & 1
        } else {
            (low >> bit) & 1
        };
        remainder = (remainder << 1) | dividend_bit;
        if remainder >= divisor {
            remainder -= divisor;
            if bit >= 128 {
                quotient_overflow = true;
            } else {
                quotient |= 1u128 << bit;
            }
        }
    }
    let limit = if negative {
        1u128 << 127
    } else {
        i128::MAX as u128
    };
    if quotient_overflow || quotient > limit {
        return None;
    }
    let has_remainder = remainder != 0;
    if negative && quotient == (1u128 << 127) {
        return Some((i128::MIN, has_remainder));
    }
    let magnitude = quotient as i128;
    Some((if negative { -magnitude } else { magnitude }, has_remainder))
}

/// Exact `a * b / d` truncating toward zero, with a 256-bit intermediate.
fn mul_div(a: i128, b: i128, d: i128) -> Option<i128> {
    mul_div_rem(a, b, d).map(|(quotient, _)| quotient)
}

/// Exact `a * b / d` rounded toward positive infinity (ceiling), with
/// a 256-bit intermediate. Truncation toward zero already *is* the
/// ceiling for negative results, so only a positive inexact quotient
/// is bumped.
fn mul_div_ceil(a: i128, b: i128, d: i128) -> Option<i128> {
    let negative = ((a < 0) != (b < 0)) != (d < 0);
    let (quotient, has_remainder) = mul_div_rem(a, b, d)?;
    if has_remainder && !negative {
        quotient.checked_add(1)
    } else {
        Some(quotient)
    }
}

impl fmt::Display for Decimal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.0 == 0 {
            return write!(f, "0");
        }
        let sign = if self.0 < 0 { "-" } else { "" };
        let magnitude = self.0.unsigned_abs();
        let int_part = magnitude / SCALE as u128;
        let frac_part = magnitude % SCALE as u128;
        if frac_part == 0 {
            return write!(f, "{sign}{int_part}");
        }
        let mut frac = format!("{frac_part:018}");
        while frac.ends_with('0') {
            frac.pop();
        }
        write!(f, "{sign}{int_part}.{frac}")
    }
}

impl Serialize for Decimal {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for Decimal {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let text = String::deserialize(deserializer)?;
        Decimal::parse(&text).map_err(serde::de::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ceiling_variants_never_round_costs_down() {
        // A fee on the smallest representable amount truncates to zero
        // but ceilings to one scaled unit — it never vanishes.
        let tiny = Decimal::parse("0.000000000000000001").unwrap();
        assert_eq!(tiny.mul_bps(1).unwrap(), Decimal::ZERO);
        assert_eq!(tiny.mul_bps_ceil(1).unwrap(), tiny);
        // Exact values are unchanged by the ceiling variant.
        assert_eq!(
            Decimal::parse("100").unwrap().mul_bps_ceil(25).unwrap(),
            Decimal::parse("0.25").unwrap()
        );
        // Negative results: truncation toward zero already is the
        // ceiling, so both variants agree.
        let negative = Decimal::parse("-0.000000000000000001").unwrap();
        assert_eq!(negative.mul_bps_ceil(1).unwrap(), Decimal::ZERO);
        // Proportional removal: 10 split 1/3 rounds up, not down.
        let rounded_up = Decimal::proportional_ceil(
            Decimal::parse("10").unwrap(),
            Decimal::parse("1").unwrap(),
            Decimal::parse("3").unwrap(),
        )
        .unwrap();
        assert_eq!(rounded_up.to_string(), "3.333333333333333334");
        // Adverse-direction price adjustment: buy slippage ceilings,
        // buy notional ceilings, averages ceiling.
        let tiny = Decimal::parse("0.000000000000000001").unwrap();
        assert_eq!(tiny.mul_ratio(10_005, 10_000).unwrap(), tiny);
        assert_eq!(
            tiny.mul_ratio_ceil(10_005, 10_000).unwrap().to_string(),
            "0.000000000000000002"
        );
        assert_eq!(
            tiny.checked_mul(Decimal::parse("1.5").unwrap()).unwrap(),
            tiny
        );
        assert_eq!(
            tiny.checked_mul_ceil(Decimal::parse("1.5").unwrap())
                .unwrap()
                .to_string(),
            "0.000000000000000002"
        );
        assert_eq!(
            Decimal::parse("10")
                .unwrap()
                .div_u64_ceil(3)
                .unwrap()
                .to_string(),
            "3.333333333333333334"
        );
    }

    #[test]
    fn parse_and_render_round_trip() {
        for text in [
            "0",
            "100000",
            "0.0088",
            "42.5",
            "-3.25",
            "0.000000000000000001",
        ] {
            let parsed = Decimal::parse(text).unwrap();
            let rendered = parsed.to_string();
            assert_eq!(Decimal::parse(&rendered).unwrap(), parsed, "for {text}");
        }
        assert_eq!(Decimal::parse("42.5").unwrap().to_string(), "42.5");
        // i128::MIN scaled: Display emits magnitude 2^127, which must
        // re-parse (unsigned accumulation) rather than overflow.
        let min = Decimal(i128::MIN);
        assert_eq!(Decimal::parse(&min.to_string()).unwrap(), min);
        assert!(Decimal::parse(&Decimal(i128::MAX).to_string()).is_ok());
    }

    #[test]
    fn parse_rejects_inexact_or_malformed() {
        for text in [
            "",
            "abc",
            "1e5",
            "1.0000000000000000001",
            ".",
            "1..2",
            "--1",
            "+1.0",
            "01.00",
            " 1 ",
            ".5",
            "1.",
            "-0",
            "42.5000",
            "0.0",
        ] {
            assert!(
                Decimal::parse(text).is_err(),
                "expected rejection: {text:?}"
            );
        }
    }

    #[test]
    fn arithmetic_is_exact_at_18_digits() {
        let price = Decimal::parse("0.008801313828148482").unwrap();
        let qty = Decimal::parse("1000").unwrap();
        assert_eq!(
            price.checked_mul(qty).unwrap().to_string(),
            "8.801313828148482"
        );
        let fee = Decimal::parse("100").unwrap().mul_bps(25).unwrap();
        assert_eq!(fee.to_string(), "0.25");
        let slipped = Decimal::parse("100")
            .unwrap()
            .mul_ratio(10_010, 10_000)
            .unwrap();
        assert_eq!(slipped.to_string(), "100.1");
    }

    #[test]
    fn mul_div_yields_exact_i128_min_results() {
        // Quotient magnitude 2^127 with a negative sign is i128::MIN.
        assert_eq!(
            Decimal(i128::MIN)
                .checked_mul(Decimal::from_i64(1))
                .unwrap(),
            Decimal(i128::MIN)
        );
        // A divisor of i128::MIN (magnitude 2^127) is representable.
        assert_eq!(
            Decimal::proportional(Decimal(i128::MIN), Decimal(1), Decimal(i128::MIN)).unwrap(),
            Decimal(1)
        );
        // The same magnitude with a positive sign still overflows.
        assert!(Decimal(i128::MIN)
            .checked_mul(Decimal::from_i64(-1))
            .is_err());
    }

    #[test]
    fn proportional_share_is_exact() {
        let total = Decimal::parse("90").unwrap();
        let share = Decimal::proportional(
            total,
            Decimal::parse("1").unwrap(),
            Decimal::parse("3").unwrap(),
        )
        .unwrap();
        assert_eq!(share.to_string(), "30");
    }
}
