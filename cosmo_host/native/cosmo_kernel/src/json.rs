//! Strict reading of JSON on top of `serde_json`, keeping every value as it was written.
//!
//! Two rules of the Rattle parser are not applied by `serde_json` when it keeps a value raw, so
//! they are checked here first: arrays and objects nest at most [`MAX_DEPTH`] deep, and a
//! `\u` surrogate is only valid as half of a pair.

use std::collections::HashSet;
use std::fmt;

use serde::de::{DeserializeSeed, Deserializer, IgnoredAny, MapAccess, SeqAccess, Visitor};
use serde::Deserialize;
use serde_json::value::RawValue;

/// The deepest nesting of arrays and objects that is read.
const MAX_DEPTH: usize = 64;

/// Reads one JSON value with nothing but white space around it.
pub(crate) fn parse(input: &[u8]) -> Option<&RawValue> {
    let text = std::str::from_utf8(input).ok()?;
    if !within_limits(text.as_bytes()) {
        return None;
    }
    serde_json::from_str(text).ok()
}

fn hex4(bytes: &[u8], at: usize) -> Option<u32> {
    let digits = bytes.get(at..at.checked_add(4)?)?;
    digits.iter().try_fold(0u32, |value, &digit| {
        Some(value * 16 + char::from(digit).to_digit(16)?)
    })
}

/// Checks the depth and the surrogates. Anything else that is wrong is left for `serde_json`.
fn within_limits(bytes: &[u8]) -> bool {
    let mut depth = 0usize;
    let mut in_string = false;
    let mut at = 0usize;
    while let Some(&byte) = bytes.get(at) {
        if in_string {
            match byte {
                b'"' => in_string = false,
                b'\\' => {
                    if bytes.get(at + 1) == Some(&b'u') {
                        match hex4(bytes, at + 2) {
                            Some(0xd800..=0xdbff) => {
                                let second = bytes.get(at + 6..at + 8) == Some(br"\u".as_slice())
                                    && matches!(hex4(bytes, at + 8), Some(0xdc00..=0xdfff));
                                if !second {
                                    return false;
                                }
                                at += 11;
                            }
                            Some(0xdc00..=0xdfff) => return false,
                            _ => at += 1,
                        }
                    } else {
                        at += 1;
                    }
                }
                _ => {}
            }
        } else {
            match byte {
                b'"' => in_string = true,
                b'[' | b'{' => {
                    depth += 1;
                    if depth > MAX_DEPTH {
                        return false;
                    }
                }
                b']' | b'}' => depth = depth.saturating_sub(1),
                _ => {}
            }
        }
        at += 1;
    }
    true
}

/// One member of an object. The key is `None` when it is written with a backslash.
pub(crate) type Member<'a> = (Option<&'a str>, &'a RawValue);

/// Every member of an object, in order, with repeated keys kept.
struct Members<'a>(Vec<Member<'a>>);

struct Key;

impl<'de> DeserializeSeed<'de> for Key {
    type Value = Option<&'de str>;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Self::Value, D::Error> {
        deserializer.deserialize_str(self)
    }
}

impl<'de> Visitor<'de> for Key {
    type Value = Option<&'de str>;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("a key")
    }

    fn visit_borrowed_str<E>(self, key: &'de str) -> Result<Self::Value, E> {
        Ok(Some(key))
    }

    // A key that had to be unescaped cannot be borrowed from the input.
    fn visit_str<E>(self, _key: &str) -> Result<Self::Value, E> {
        Ok(None)
    }
}

impl<'de> Deserialize<'de> for Members<'de> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct Object;

        impl<'de> Visitor<'de> for Object {
            type Value = Members<'de>;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("an object")
            }

            fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
                let mut members = Vec::new();
                while let Some(key) = map.next_key_seed(Key)? {
                    members.push((key, map.next_value()?));
                }
                Ok(Members(members))
            }
        }

        deserializer.deserialize_map(Object)
    }
}

/// The members of an object as written, or `None` when the value is not an object.
pub(crate) fn all_members(value: &RawValue) -> Option<Vec<Member<'_>>> {
    if !value.get().starts_with('{') {
        return None;
    }
    serde_json::from_str::<Members<'_>>(value.get())
        .ok()
        .map(|members| members.0)
}

/// The keys and values of an object whose keys are neither repeated nor written with a backslash.
pub(crate) fn members(value: &RawValue) -> Option<Vec<(&str, &RawValue)>> {
    let all = all_members(value)?;
    let mut seen = HashSet::with_capacity(all.len());
    all.into_iter()
        .map(|(key, value)| {
            let key = key?;
            seen.insert(key).then_some((key, value))
        })
        .collect()
}

/// The items of an array of at most `most`.
pub(crate) fn items(value: &RawValue, most: usize) -> Option<Vec<&RawValue>> {
    if !value.get().starts_with('[') {
        return None;
    }
    let items: Vec<&RawValue> = serde_json::from_str(value.get()).ok()?;
    (items.len() <= most).then_some(items)
}

/// A list's first `most` values. The rest of the list is read past and not kept.
pub(crate) fn first(value: &RawValue, most: usize) -> Option<Vec<&RawValue>> {
    struct First(usize);
    impl<'de> Visitor<'de> for First {
        type Value = Vec<&'de RawValue>;

        fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
            formatter.write_str("a list")
        }

        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
            let mut items = Vec::new();
            while items.len() < self.0 {
                match seq.next_element()? {
                    Some(item) => items.push(item),
                    None => return Ok(items),
                }
            }
            while seq.next_element::<IgnoredAny>()?.is_some() {}
            Ok(items)
        }
    }
    serde_json::Deserializer::from_str(value.get())
        .deserialize_seq(First(most))
        .ok()
}

/// A string's content as written, without its quotes.
pub(crate) fn string(value: &RawValue) -> Option<&str> {
    value.get().strip_prefix('"')?.strip_suffix('"')
}

/// A string that is written without a backslash, so that its bytes are its value.
pub(crate) fn text(value: &RawValue) -> Option<&str> {
    string(value).filter(|content| !content.contains('\\'))
}

/// `true` or `false`.
pub(crate) fn flag(value: &RawValue) -> Option<bool> {
    match value.get() {
        "true" => Some(true),
        "false" => Some(false),
        _ => None,
    }
}

/// A whole number from 0 to `u64::MAX`, written without a sign, a point or an exponent.
pub(crate) fn unsigned(value: &RawValue) -> Option<u64> {
    let digits = value.get();
    if !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    digits.parse().ok()
}
