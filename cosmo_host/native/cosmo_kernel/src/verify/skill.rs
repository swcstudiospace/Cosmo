//! The skill call verifier. It knows no skill by name: every check reads the manifest entry.

use std::borrow::Cow;

use serde_json::value::RawValue;

use super::evidence::{
    bytes, number, object, pick, reply, sha256_hex, string, Delivery, Reason, Verdict, BAD_REQUEST,
};
use super::Fields;
use crate::json;

/// The most bytes of a skill's id.
const MAX_ID: usize = 256;

/// A valid manifest entry.
#[derive(Clone, Debug)]
pub struct Descriptor<'a> {
    pub id: Cow<'a, str>,
    pub path: Cow<'a, str>,
    pub bytes: u32,
    pub sha256: Cow<'a, str>,
}

impl<'a> Descriptor<'a> {
    /// The request's `skill`. `Ok(None)` is an entry that is not valid; a value that is not an
    /// object, or that repeats a key, is a bad request.
    fn read(value: Option<&'a RawValue>) -> Result<Option<Self>, Reason> {
        let members = value.and_then(object).ok_or(BAD_REQUEST)?;
        let [id, path, size, sha256] =
            pick(&members, ["id", "path", "bytes", "sha256"]).ok_or(BAD_REQUEST)?;
        Ok(Self::valid(id, path, size, sha256))
    }

    fn valid(
        id: Option<&'a RawValue>,
        path: Option<&'a RawValue>,
        size: Option<&'a RawValue>,
        sha256: Option<&'a RawValue>,
    ) -> Option<Self> {
        let id = string(id?)?;
        if id.is_empty()
            || id.len() > MAX_ID
            || id
                .bytes()
                .any(|byte| byte < 0x20 || byte == b'"' || byte == b'\\')
        {
            return None;
        }
        let path = string(path?)?;
        if path.strip_suffix("/SKILL.json") != Some(id.as_ref()) {
            return None;
        }
        let sha256 = string(sha256?)?;
        if sha256.len() != 64
            || !sha256
                .bytes()
                .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
        {
            return None;
        }
        Some(Self {
            id,
            path,
            bytes: number(size)?,
            sha256,
        })
    }
}

/// `LOAD`: whether a file's bytes are the ones that the manifest entry names.
///
/// # Errors
///
/// The first check that failed.
pub fn load(descriptor: Option<&Descriptor<'_>>, file: &[u8]) -> Result<(), Reason> {
    let skill = descriptor.ok_or("descriptor")?;
    if usize::try_from(skill.bytes).ok() != Some(file.len()) {
        return Err("length");
    }
    if sha256_hex(file) != skill.sha256 {
        return Err("digest");
    }
    Ok(())
}

/// What a `skill_read` result holds, checked against the entry and the file.
fn result(skill: &Descriptor<'_>, file: &[u8], output: &[u8]) -> Result<(), Reason> {
    let members = json::parse(output).and_then(object).ok_or("wrong_skill")?;
    let [Some(id), Some(path), Some(sha256), Some(size), Some(content)] =
        pick(&members, ["id", "path", "sha256", "bytes", "content"]).ok_or("wrong_skill")?
    else {
        return Err("wrong_skill");
    };
    if string(id).as_ref() != Some(&skill.id)
        || string(path).as_ref() != Some(&skill.path)
        || string(sha256).as_ref() != Some(&skill.sha256)
        || number(Some(size)) != Some(skill.bytes)
    {
        return Err("wrong_skill");
    }
    if string(content).is_none_or(|content| content.as_bytes() != file) {
        return Err("content");
    }
    Ok(())
}

/// `CALL`: what the model is given after `skill_read` ran.
pub fn call(descriptor: Option<&Descriptor<'_>>, file: &[u8], delivery: &Delivery) -> Verdict {
    let checked = load(descriptor, file).and_then(|()| {
        let skill = descriptor.ok_or("descriptor")?;
        // The whole result is required.
        if usize::try_from(delivery.output_len).ok() != Some(delivery.output.len()) {
            return Err("output_length");
        }
        result(skill, file, &delivery.output)
    });
    match checked {
        Ok(()) => delivery.verdict(),
        Err(reason) => Verdict::Failed(reason),
    }
}

/// Answers one event of the skill machine.
pub(super) fn answer(event: &str, fields: &Fields<'_>) -> Result<String, Reason> {
    if !matches!(event, "LOAD" | "CALL") {
        return Err("unknown event");
    }
    let descriptor = Descriptor::read(fields.skill)?;
    let file = bytes(fields.file)?;
    let verdict = if event == "LOAD" {
        load(descriptor.as_ref(), &file).into()
    } else {
        let delivery = Delivery::read(
            fields.cap,
            fields.marker,
            fields.output_len,
            fields.output,
            fields.delivered,
        )?;
        call(descriptor.as_ref(), &file, &delivery)
    };
    Ok(reply(verdict, Some(&file)))
}
