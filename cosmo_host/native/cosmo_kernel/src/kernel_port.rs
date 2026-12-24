//! What the kernel port answers to each request: one step of the phase or the cycle machine. It
//! mirrors `kernel/core/kernel_port/src/main.rt`.

use serde_json::value::RawValue;

use crate::cycle::{self, Cycle};
use crate::json;
use crate::phase::{self, Origin, State};

/// The reply to a frame whose announced length is too large.
pub const FRAME_TOO_LARGE: &[u8] = br#"{"error":"frame too large"}"#;

/// The machines that one port process holds.
#[derive(Debug, Default)]
pub struct Machines {
    state: State,
    origin: Origin,
    cycle: Cycle,
}

#[derive(Default)]
struct Request<'a> {
    machine: Option<&'a RawValue>,
    event: Option<&'a RawValue>,
    evidence: Option<&'a RawValue>,
    power_veto: Option<&'a RawValue>,
    branches: Option<&'a RawValue>,
    branch: Option<&'a RawValue>,
    truth: Option<&'a RawValue>,
    beauty: Option<&'a RawValue>,
    power: Option<&'a RawValue>,
}

/// Every error message is a fixed string with nothing to escape.
type Refused = &'static str;

fn request(input: &[u8]) -> Result<Request<'_>, Refused> {
    let root = json::parse(input).ok_or("invalid JSON")?;
    let members = json::all_members(root).ok_or("expected an object")?;
    let mut out = Request::default();
    for (key, value) in members {
        let slot = match key.ok_or("escaped key")? {
            "machine" => &mut out.machine,
            "event" => &mut out.event,
            "evidence" => &mut out.evidence,
            "power_veto" => &mut out.power_veto,
            "branches" => &mut out.branches,
            "branch" => &mut out.branch,
            "truth" => &mut out.truth,
            "beauty" => &mut out.beauty,
            "power" => &mut out.power,
            _ => continue,
        };
        if slot.replace(value).is_some() {
            return Err("duplicate key");
        }
    }
    Ok(out)
}

fn flag(value: Option<&RawValue>) -> Result<bool, Refused> {
    value.map_or(Ok(false), |value| {
        json::flag(value).ok_or("expected a boolean")
    })
}

fn number(value: Option<&RawValue>) -> Result<u32, Refused> {
    let digits = value.ok_or("missing number")?.get();
    if !digits.starts_with(|first: char| first == '-' || first.is_ascii_digit()) {
        return Err("expected a number");
    }
    digits.bytes().try_fold(0u32, |total, byte| {
        if !byte.is_ascii_digit() {
            return Err("expected a non-negative integer");
        }
        total
            .checked_mul(10)
            .and_then(|tens| tens.checked_add(u32::from(byte - b'0')))
            .ok_or("number out of range")
    })
}

/// A branch count or number. One past `usize` is as far out of range as any.
fn index(value: Option<&RawValue>) -> Result<usize, Refused> {
    number(value).map(|number| usize::try_from(number).unwrap_or(usize::MAX))
}

fn cycle_event(name: &str, fields: &Request<'_>) -> Result<cycle::Event, Refused> {
    Ok(match name {
        "OPEN" => cycle::Event::Open {
            branches: index(fields.branches)?,
        },
        "SCORE" => cycle::Event::Score {
            branch: index(fields.branch)?,
            truth: number(fields.truth)?,
            beauty: number(fields.beauty)?,
            power: number(fields.power)?,
            power_veto: flag(fields.power_veto)?,
        },
        "COLLAPSE_CHOICE" => cycle::Event::CollapseChoice {
            branch: index(fields.branch)?,
        },
        "COLLAPSE_SURGE" => cycle::Event::CollapseSurge,
        "EMIT" => cycle::Event::Emit,
        "ARCHIVE" => cycle::Event::Archive,
        _ => return Err("unknown event"),
    })
}

impl Machines {
    /// Answers one request's payload.
    pub fn handle(&mut self, payload: &[u8]) -> Vec<u8> {
        match self.answer(payload) {
            Ok(reply) => reply,
            Err(message) => format!(r#"{{"error":"{message}"}}"#),
        }
        .into_bytes()
    }

    fn answer(&mut self, payload: &[u8]) -> Result<String, Refused> {
        let fields = request(payload)?;
        let machine = fields
            .machine
            .and_then(json::text)
            .ok_or("missing machine")?;
        let name = fields.event.and_then(json::text).ok_or("missing event")?;
        match machine {
            "phase" => {
                if name == "RESET" {
                    self.state = State::default();
                    self.origin = Origin::default();
                    return Ok(self.phase_reply(true));
                }
                let event = phase::Event::from_name(name).ok_or("unknown event")?;
                let evidence = flag(fields.evidence)?;
                let next = phase::step(self.state, event, self.origin, evidence);
                self.state = next.state;
                self.origin = next.origin;
                Ok(self.phase_reply(next.accepted))
            }
            "cycle" => {
                if name == "RESET" {
                    self.cycle = Cycle::new();
                    return Ok(self.cycle_reply(true));
                }
                let event = cycle_event(name, &fields)?;
                let accepted = self.cycle.step(event);
                Ok(self.cycle_reply(accepted))
            }
            _ => Err("unknown machine"),
        }
    }

    fn phase_reply(&self, accepted: bool) -> String {
        format!(
            r#"{{"accepted":{accepted},"state":"{}","origin":"{}"}}"#,
            self.state.name(),
            self.origin.name()
        )
    }

    fn cycle_reply(&self, accepted: bool) -> String {
        let chosen = self
            .cycle
            .chosen()
            .map(|branch| format!(r#","chosen":{branch}"#))
            .unwrap_or_default();
        format!(
            r#"{{"accepted":{accepted},"stage":"{}"{chosen},"deadlock":{}}}"#,
            self.cycle.stage().name(),
            self.cycle.deadlocked()
        )
    }
}
