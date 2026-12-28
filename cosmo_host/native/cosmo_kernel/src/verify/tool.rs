//! The tool call verifier. It knows no tool by name: every check reads the descriptor.

use std::borrow::Cow;
use std::collections::HashSet;

use serde_json::value::RawValue;

use super::evidence::{
    bytes, object, pick, reply, string, Delivery, Member, Reason, Verdict, BAD_REQUEST,
};
use super::Fields;
use crate::json;

/// The most bytes of a tool's name.
const MAX_NAME: usize = 128;
/// The most required names, and the most typed members, of a descriptor.
const MAX_ARGUMENTS: usize = 256;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Class {
    Read,
    Write,
    Execute,
    External,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Decision {
    Allow,
    Ask,
    Deny,
}

/// The JSON kind that an argument must have.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    String,
    Integer,
    Number,
    Boolean,
    Object,
    Array,
    Null,
    Any,
}

impl Kind {
    fn named(name: &str) -> Option<Self> {
        Some(match name {
            "string" => Self::String,
            "integer" => Self::Integer,
            "number" => Self::Number,
            "boolean" => Self::Boolean,
            "object" => Self::Object,
            "array" => Self::Array,
            "null" => Self::Null,
            "any" => Self::Any,
            _ => return None,
        })
    }

    /// Whether a value of valid JSON has this kind. `null` is accepted for every kind.
    fn accepts(self, value: &RawValue) -> bool {
        let text = value.get();
        let first = text.bytes().next();
        text == "null"
            || match self {
                Self::String => first == Some(b'"'),
                Self::Integer | Self::Number => {
                    first.is_some_and(|first| first == b'-' || first.is_ascii_digit())
                }
                Self::Boolean => text == "true" || text == "false",
                Self::Object => first == Some(b'{'),
                Self::Array => first == Some(b'['),
                Self::Null => false,
                Self::Any => true,
            }
    }
}

/// A valid tool descriptor.
#[derive(Clone, Debug)]
pub struct Descriptor<'a> {
    pub name: Cow<'a, str>,
    pub class: Class,
    pub decision: Decision,
    pub required: Vec<Cow<'a, str>>,
    pub types: Vec<(Cow<'a, str>, Kind)>,
}

impl<'a> Descriptor<'a> {
    /// The request's `tool`. `Ok(None)` is a descriptor that is not valid; a value that is not an
    /// object, or that repeats a key, is a bad request.
    fn read(value: Option<&'a RawValue>) -> Result<Option<Self>, Reason> {
        let members = value.and_then(object).ok_or(BAD_REQUEST)?;
        let [name, class, decision, required, types] =
            pick(&members, ["name", "class", "decision", "required", "types"])
                .ok_or(BAD_REQUEST)?;
        let types = types.and_then(object);
        // Too many members make the descriptor invalid, so their keys are not compared.
        if types
            .as_deref()
            .is_some_and(|types| types.len() <= MAX_ARGUMENTS && repeats(types))
        {
            return Err(BAD_REQUEST);
        }
        Ok(Self::valid(name, class, decision, required, types))
    }

    fn valid(
        name: Option<&'a RawValue>,
        class: Option<&'a RawValue>,
        decision: Option<&'a RawValue>,
        required: Option<&'a RawValue>,
        types: Option<Vec<Member<'a>>>,
    ) -> Option<Self> {
        let name = string(name?)?;
        if name.is_empty()
            || name.len() > MAX_NAME
            || name
                .bytes()
                .any(|byte| byte < 0x20 || byte == b'"' || byte == b'\\')
        {
            return None;
        }
        let class = match string(class?)?.as_ref() {
            "read" => Class::Read,
            "write" => Class::Write,
            "execute" => Class::Execute,
            "external" => Class::External,
            _ => return None,
        };
        let decision = match string(decision?)?.as_ref() {
            "allow" => Decision::Allow,
            "ask" => Decision::Ask,
            "deny" => Decision::Deny,
            _ => return None,
        };
        let required = json::items(required?, MAX_ARGUMENTS)?
            .into_iter()
            .map(string)
            .collect::<Option<Vec<_>>>()?;
        let types = types.filter(|types| types.len() <= MAX_ARGUMENTS)?;
        let types = types
            .into_iter()
            .map(|(key, kind)| Some((key, Kind::named(&string(kind)?)?)))
            .collect::<Option<Vec<_>>>()?;
        Some(Self {
            name,
            class,
            decision,
            required,
            types,
        })
    }
}

fn repeats(members: &[Member<'_>]) -> bool {
    let mut seen = HashSet::with_capacity(members.len());
    !members.iter().all(|(key, _)| seen.insert(key.as_ref()))
}

/// A call as the session is about to run it.
#[derive(Clone, Copy, Debug)]
pub struct Call<'a> {
    pub name: &'a str,
    pub approved: bool,
    /// The JSON arguments the gate or operator decided on.
    pub decided: &'a [u8],
    /// The JSON arguments about to run.
    pub executed: &'a [u8],
}

/// The checks before a call runs, giving the descriptor and the members of its arguments.
fn admit<'a, 'd, 'c>(
    descriptor: Option<&'a Descriptor<'d>>,
    call: Call<'c>,
) -> Result<(&'a Descriptor<'d>, Vec<Member<'c>>), Reason> {
    let tool = descriptor.ok_or("descriptor")?;
    if call.name != tool.name {
        return Err("name");
    }
    if tool.decision == Decision::Deny || (tool.class == Class::External && !call.approved) {
        return Err("approval");
    }
    if call.decided != call.executed {
        return Err("args_changed");
    }
    let arguments = json::parse(call.executed).and_then(object).ok_or("args")?;
    Ok((tool, arguments))
}

/// `GATE`: whether the call may run.
///
/// # Errors
///
/// The first check that failed.
pub fn gate(descriptor: Option<&Descriptor<'_>>, call: Call<'_>) -> Result<(), Reason> {
    let (tool, members) = admit(descriptor, call)?;
    arguments(tool, &members)
}

/// The checks of the arguments: before a call runs, and again once it has succeeded.
fn arguments(tool: &Descriptor<'_>, members: &[Member<'_>]) -> Result<(), Reason> {
    if tool.class != Class::Read
        && members
            .iter()
            .any(|(key, value)| key == "_truncated" && value.get() == "true")
    {
        return Err("truncated_args");
    }
    let present = |name: &str| {
        let mut found = members.iter().filter(|(key, _)| key == name).peekable();
        found.peek().is_some() && found.all(|(_, value)| value.get() != "null")
    };
    if !tool.required.iter().all(|name| present(name)) {
        return Err("missing_argument");
    }
    let typed = members.iter().all(|(key, value)| {
        tool.types
            .iter()
            .find(|(name, _)| name == key)
            .is_none_or(|(_, kind)| kind.accepts(value))
    });
    if !typed {
        return Err("wrong_type");
    }
    Ok(())
}

/// `CALL`: what became of a call that ran. `ok` says whether the tool succeeded.
pub fn call(
    descriptor: Option<&Descriptor<'_>>,
    call: Call<'_>,
    ok: bool,
    delivery: &Delivery,
) -> Verdict {
    let checked = admit(descriptor, call).and_then(|(tool, members)| {
        if ok {
            arguments(tool, &members)
        } else {
            Ok(())
        }
    });
    match checked {
        Ok(()) => delivery.verdict(),
        Err(reason) => Verdict::Failed(reason),
    }
}

/// `EFFECT`: whether what was read back is what was meant to be written.
///
/// # Errors
///
/// `effect_mismatch` when the bytes differ.
pub fn effect(expected: &[u8], observed: &[u8]) -> Result<(), Reason> {
    if expected == observed {
        Ok(())
    } else {
        Err("effect_mismatch")
    }
}

/// Answers one event of the tool machine.
pub(super) fn answer(event: &str, fields: &Fields<'_>) -> Result<String, Reason> {
    match event {
        "LOAD" => {
            let checked = Descriptor::read(fields.tool)?.map(drop).ok_or("descriptor");
            Ok(reply(checked.into(), None))
        }
        "GATE" | "CALL" => {
            let descriptor = Descriptor::read(fields.tool)?;
            let members = fields.call.and_then(object).ok_or(BAD_REQUEST)?;
            let [name, approved, ok] =
                pick(&members, ["name", "approved", "ok"]).ok_or(BAD_REQUEST)?;
            let name = name.and_then(string).ok_or(BAD_REQUEST)?;
            let approved = approved.and_then(json::flag).ok_or(BAD_REQUEST)?;
            let decided = bytes(fields.decided)?;
            let executed = bytes(fields.executed)?;
            let request = Call {
                name: &name,
                approved,
                decided: &decided,
                executed: &executed,
            };
            if event == "GATE" {
                let checked = gate(descriptor.as_ref(), request);
                return Ok(reply(checked.into(), Some(&executed)));
            }
            let ok = ok.and_then(json::flag).ok_or(BAD_REQUEST)?;
            let delivery = Delivery::read(
                fields.cap,
                fields.marker,
                fields.output_len,
                fields.output,
                fields.delivered,
            )?;
            let verdict = call(descriptor.as_ref(), request, ok, &delivery);
            Ok(reply(verdict, Some(&delivery.delivered)))
        }
        "EFFECT" => {
            let expected = bytes(fields.expected)?;
            let observed = bytes(fields.observed)?;
            Ok(reply(effect(&expected, &observed).into(), Some(&observed)))
        }
        _ => Err("unknown event"),
    }
}
