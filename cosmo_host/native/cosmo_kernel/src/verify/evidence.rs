//! What both verifiers share: strict reading of request values, the digest, the delivery relation
//! and the verdict reply.

use std::borrow::Cow;
use std::fmt::{self, Write};

use serde::de::{DeserializeSeed, Deserializer, MapAccess, Visitor};
use serde_json::value::RawValue;
use sha2::{Digest, Sha256};

use crate::json;

/// Every error message and reason is a fixed string with nothing to escape.
pub type Reason = &'static str;

/// The error of a required field that is missing, mistyped, duplicated or not valid hex.
pub(super) const BAD_REQUEST: Reason = "bad request";

/// What a check of a call concluded.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verdict {
    Verified,
    /// The delivered bytes are the prefix of the output followed by the marker.
    Truncated,
    /// The first check that failed.
    Failed(Reason),
}

impl From<Result<(), Reason>> for Verdict {
    fn from(checked: Result<(), Reason>) -> Self {
        checked.map_or_else(Self::Failed, |()| Self::Verified)
    }
}

/// The verdict reply. `subject` is what the reply's `sha256` is taken over.
pub(super) fn reply(verdict: Verdict, subject: Option<&[u8]>) -> String {
    let (verdict, reason) = match verdict {
        Verdict::Verified => ("verified", "ok"),
        Verdict::Truncated => ("truncated", "cut"),
        Verdict::Failed(reason) => ("failed", reason),
    };
    let mut reply = format!(r#"{{"accepted":true,"verdict":"{verdict}","reason":"{reason}""#);
    if let Some(subject) = subject {
        reply.push_str(r#","sha256":""#);
        reply.push_str(&sha256_hex(subject));
        reply.push('"');
    }
    reply.push('}');
    reply
}

/// The SHA-256 of `bytes` in lowercase hex.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(64);
    for byte in Sha256::digest(bytes) {
        // Writing to a string cannot fail.
        let _ = write!(out, "{byte:02x}");
    }
    out
}

/// What the host kept of a tool's output, beside the output itself.
#[derive(Clone, Debug)]
pub struct Delivery {
    /// The largest delivered size.
    pub cap: u32,
    /// The note added to a cut result.
    pub marker: Vec<u8>,
    /// The size of the tool's whole output.
    pub output_len: u32,
    /// The output's first bytes.
    pub output: Vec<u8>,
    /// What the host keeps and shows the model.
    pub delivered: Vec<u8>,
}

impl Delivery {
    /// Whether `delivered` is the whole output, or exactly its cut prefix and the marker.
    pub fn verdict(&self) -> Verdict {
        let cap = usize::try_from(self.cap).unwrap_or(usize::MAX);
        let output_len = usize::try_from(self.output_len).unwrap_or(usize::MAX);
        let output = self.output.as_slice();
        if output_len <= cap {
            return if output.len() != output_len {
                Verdict::Failed("output_length")
            } else if self.delivered != output {
                Verdict::Failed("output_changed")
            } else {
                Verdict::Verified
            };
        }
        let limit = cap.saturating_sub(self.marker.len());
        if output.len() <= limit || output.len() > output_len {
            return Verdict::Failed("output_length");
        }
        // The cut never falls inside a UTF-8 character.
        let cut = (1..=limit)
            .rev()
            .find(|&at| !matches!(output.get(at), Some(0x80..=0xbf)))
            .unwrap_or(0);
        let prefix = output.get(..cut);
        if prefix.is_some() && self.delivered.strip_suffix(self.marker.as_slice()) == prefix {
            Verdict::Truncated
        } else {
            Verdict::Failed("output_changed")
        }
    }

    /// The delivery fields of a `CALL` request.
    pub(super) fn read(
        cap: Option<&RawValue>,
        marker: Option<&RawValue>,
        output_len: Option<&RawValue>,
        output: Option<&RawValue>,
        delivered: Option<&RawValue>,
    ) -> Result<Self, Reason> {
        let cap = number(cap).ok_or(BAD_REQUEST)?;
        let marker = bytes(marker)?;
        if usize::try_from(cap).is_ok_and(|cap| cap < marker.len()) {
            return Err(BAD_REQUEST);
        }
        Ok(Self {
            cap,
            marker,
            output_len: number(output_len).ok_or(BAD_REQUEST)?,
            output: bytes(output)?,
            delivered: bytes(delivered)?,
        })
    }
}

/// A string as its value, borrowed when nothing in it is escaped.
struct Text;

impl<'de> DeserializeSeed<'de> for Text {
    type Value = Cow<'de, str>;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Self::Value, D::Error> {
        deserializer.deserialize_str(self)
    }
}

impl<'de> Visitor<'de> for Text {
    type Value = Cow<'de, str>;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("a string")
    }

    fn visit_borrowed_str<E>(self, text: &'de str) -> Result<Self::Value, E> {
        Ok(Cow::Borrowed(text))
    }

    fn visit_str<E>(self, text: &str) -> Result<Self::Value, E> {
        Ok(Cow::Owned(text.to_owned()))
    }
}

/// One member of an object: its unescaped key and its value as written.
pub(super) type Member<'a> = (Cow<'a, str>, &'a RawValue);

/// Every member of an object, in order, with repeated keys kept.
struct Object;

impl<'de> Visitor<'de> for Object {
    type Value = Vec<Member<'de>>;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("an object")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
        let mut members = Vec::new();
        while let Some(key) = map.next_key_seed(Text)? {
            members.push((key, map.next_value()?));
        }
        Ok(members)
    }
}

/// The members of an object, or `None` when the value is not an object.
pub(super) fn object(value: &RawValue) -> Option<Vec<Member<'_>>> {
    serde_json::Deserializer::from_str(value.get())
        .deserialize_map(Object)
        .ok()
}

/// The values of the known keys `names`, or `None` when one of them is repeated. Other keys are
/// ignored.
pub(super) fn pick<'a, const N: usize>(
    members: &[Member<'a>],
    names: [&str; N],
) -> Option<[Option<&'a RawValue>; N]> {
    let mut picked = [None; N];
    for (key, value) in members {
        let slot = names.iter().position(|name| *name == key.as_ref());
        if let Some(slot) = slot.and_then(|at| picked.get_mut(at)) {
            if slot.replace(*value).is_some() {
                return None;
            }
        }
    }
    Some(picked)
}

/// A string's unescaped value.
pub(super) fn string(value: &RawValue) -> Option<Cow<'_, str>> {
    Text.deserialize(&mut serde_json::Deserializer::from_str(value.get()))
        .ok()
}

/// A decimal integer from 0 to `u32::MAX`, written without a sign, a fraction or an exponent.
pub(super) fn number(value: Option<&RawValue>) -> Option<u32> {
    value
        .and_then(json::unsigned)
        .and_then(|number| u32::try_from(number).ok())
}

fn nibble(digit: u8) -> Option<u8> {
    match digit {
        b'0'..=b'9' => Some(digit - b'0'),
        b'a'..=b'f' => Some(digit - b'a' + 10),
        _ => None,
    }
}

/// The bytes of a required lowercase hex string.
pub(super) fn bytes(value: Option<&RawValue>) -> Result<Vec<u8>, Reason> {
    let text = value.and_then(string).ok_or(BAD_REQUEST)?;
    let (pairs, odd) = text.as_bytes().as_chunks::<2>();
    if !odd.is_empty() {
        return Err(BAD_REQUEST);
    }
    pairs
        .iter()
        .map(|&[high, low]| Some(nibble(high)? << 4 | nibble(low)?))
        .collect::<Option<Vec<u8>>>()
        .ok_or(BAD_REQUEST)
}
