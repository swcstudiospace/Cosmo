//! Origin: wanda
//!
//! The core protocol: the frame envelope `{"v":1,"seq":N,"type":"…","run_id":"…","body":{…}}`,
//! the events read from bodies, the effects written back, and what the core answers to each frame.
//! Nothing here does IO.
//!
//! Reading a body is strict: a field that is missing, mistyped, repeated or unknown makes the
//! event invalid.

use std::fmt::Write as _;

use serde_json::value::RawValue;

pub use crate::frame::MAX_FRAME;
use crate::json;
use crate::turn::edit::{self, Span, Verdict, MAX_EDITS, MAX_SHOWN};
use crate::turn::{
    Args, Call, Class, Config, Decision, Effect, Event, Input, Lane, Machine, Mode, Point, Row,
    Source, Status, Tool, Unfinished, MAX_ARGS,
};

/// The protocol version that this core speaks.
pub const VERSION: u64 = 1;
/// The longest `run_id`, in bytes as written. It keeps every answer of the core's own small.
pub const MAX_RUN_ID: usize = 128;
/// The longest id or tool name, in bytes.
pub const MAX_NAME: usize = 128;
/// The most calls in one reply.
pub const MAX_CALLS: usize = 128;
/// The most tools, unfinished calls or names in one list.
pub const MAX_LIST: usize = 256;
/// The longest delta, which leaves room for the frame that passes it on.
pub const MAX_DELTA: usize = 1_044_480;
/// The most names at the top of a call's arguments.
pub const MAX_KEYS: usize = 1024;

/// Why a frame was not taken.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    InvalidJson,
    InvalidEnvelope,
    UnknownType,
    UnsupportedVersion,
    FrameTooLarge,
    InvalidEvent,
    WrongRun,
}

impl Reason {
    fn name(self) -> &'static str {
        match self {
            Reason::InvalidJson => "invalid_json",
            Reason::InvalidEnvelope => "invalid_envelope",
            Reason::UnknownType => "unknown_type",
            Reason::UnsupportedVersion => "unsupported_version",
            Reason::FrameTooLarge => "frame_too_large",
            Reason::InvalidEvent => "invalid_event",
            Reason::WrongRun => "wrong_run",
        }
    }
}

/// What to do with one frame.
#[derive(Debug, PartialEq, Eq)]
pub enum Answer {
    /// Send the payload back as it came.
    Echo,
    /// Send these frames, in order, and go on. There may be none.
    Reply(Vec<Vec<u8>>),
    /// Send this frame and end: the host and the core speak different versions.
    Fatal(Vec<u8>),
    /// Send this frame and end: what had to be written is over `MAX_FRAME`.
    TooLarge(Vec<u8>),
}

/// One run's side of the protocol.
#[derive(Debug, Default)]
pub struct Session {
    /// The `seq` of the next frame that the core writes itself.
    seq: u64,
    machine: Machine,
    /// The run that this process was opened for, as written.
    run: Option<String>,
}

struct Envelope<'a> {
    kind: &'a str,
    /// The `run_id` as written, without its quotes, so it can be copied into an answer.
    run_id: &'a str,
    body: &'a RawValue,
}

enum Reject {
    /// It is not an object with exactly the five fields, each of its own type.
    Shape,
    /// It is for another version of the protocol.
    Version,
}

fn envelope(root: &RawValue) -> Result<Envelope<'_>, Reject> {
    let members = json::all_members(root).ok_or(Reject::Shape)?;
    let (mut version, mut seq, mut kind, mut run_id, mut body) = (None, None, None, None, None);
    let mut bad = false;
    for (key, value) in members {
        match key {
            Some("v") => match (version, json::unsigned(value)) {
                (None, Some(found)) => version = Some(found),
                _ => bad = true,
            },
            Some("seq") => match (seq, json::unsigned(value)) {
                (None, Some(found)) => seq = Some(found),
                _ => bad = true,
            },
            Some("type") => match (kind, json::text(value)) {
                (None, Some(found)) => kind = Some(found),
                _ => bad = true,
            },
            Some("run_id") => match (run_id, json::string(value)) {
                (None, Some(found)) if found.len() <= MAX_RUN_ID => run_id = Some(found),
                _ => bad = true,
            },
            Some("body") => {
                bad |= body.is_some() || !value.get().starts_with('{');
                body = Some(value);
            }
            _ => bad = true,
        }
    }
    // Another version may have other fields, so its number is judged first.
    match version {
        Some(VERSION) => {}
        Some(_) => return Err(Reject::Version),
        None => return Err(Reject::Shape),
    }
    match (seq, kind, run_id, body) {
        (Some(_), Some(kind), Some(run_id), Some(body)) if !bad => {
            Ok(Envelope { kind, run_id, body })
        }
        _ => Err(Reject::Shape),
    }
}

/// The members of an object that has no name outside `known`.
struct Object<'a>(Vec<(&'a str, &'a RawValue)>);

impl<'a> Object<'a> {
    fn read(value: &'a RawValue, known: &[&str]) -> Option<Self> {
        let members = json::members(value)?;
        members
            .iter()
            .all(|(name, _)| known.contains(name))
            .then_some(Object(members))
    }

    fn find(&self, name: &str) -> Option<&'a RawValue> {
        self.0
            .iter()
            .find(|(key, _)| *key == name)
            .map(|&(_, value)| value)
    }

    fn name(&self, key: &str) -> Option<String> {
        name(self.find(key)?)
    }

    fn text(&self, key: &str) -> Option<&'a str> {
        json::text(self.find(key)?)
    }

    fn flag(&self, key: &str) -> Option<bool> {
        json::flag(self.find(key)?)
    }

    fn number(&self, key: &str) -> Option<u64> {
        json::unsigned(self.find(key)?)
    }

    /// A flag that is false when it is left out.
    fn switch(&self, key: &str) -> Option<bool> {
        self.find(key).map_or(Some(false), json::flag)
    }

    /// A list that is empty when it is left out.
    fn list(&self, key: &str) -> Option<Vec<&'a RawValue>> {
        self.find(key)
            .map_or_else(|| Some(Vec::new()), |value| json::items(value, MAX_LIST))
    }
}

/// An id or a tool name.
fn name(value: &RawValue) -> Option<String> {
    json::text(value)
        .filter(|text| !text.is_empty() && text.len() <= MAX_NAME)
        .map(str::to_owned)
}

fn args(value: &RawValue) -> Option<Args> {
    let text = value.get();
    if text.len() > MAX_ARGS {
        return None;
    }
    // An object with too many names, or with one repeated or written with a backslash, gives no
    // names, which settles its call as `bad_arguments` and leaves the rest of the batch.
    let keys = json::members(value)
        .filter(|members| members.len() <= MAX_KEYS)
        .map(|members| members.iter().map(|&(key, _)| key.to_owned()).collect());
    Some(Args {
        json: text.to_owned(),
        keys,
    })
}

fn call(value: &RawValue) -> Option<Call> {
    let object = Object::read(value, &["id", "name", "args"])?;
    Some(Call {
        id: object.name("id")?,
        name: object.name("name")?,
        args: args(object.find("args")?)?,
    })
}

fn calls(value: &RawValue) -> Option<Vec<Call>> {
    let mut bytes = 0usize;
    let mut calls: Vec<Call> = Vec::new();
    for item in json::items(value, MAX_CALLS)? {
        let call = call(item)?;
        bytes = bytes.saturating_add(call.args.json.len());
        // Results, and the model's next request, name a call by its id alone.
        if bytes > MAX_ARGS || calls.iter().any(|existing| existing.id == call.id) {
            return None;
        }
        calls.push(call);
    }
    Some(calls)
}

fn tool(value: &RawValue) -> Option<Tool> {
    let object = Object::read(
        value,
        &[
            "name",
            "class",
            "decision",
            "interruptible",
            "ends_turn",
            "required",
        ],
    )?;
    let tool_name = object.name("name")?;
    let class = match object.text("class")? {
        "read" => Class::Read,
        "write" => Class::Write,
        "execute" => Class::Execute,
        "external" => Class::External,
        _ => return None,
    };
    // What a tool that declares nothing may do follows from its class.
    let decision = match object.find("decision").map(json::text) {
        None => None,
        Some(Some("allow")) => Some(Decision::Allow),
        Some(Some("ask")) => Some(Decision::Ask),
        Some(Some("deny")) => Some(Decision::Deny),
        Some(_) => return None,
    };
    Some(Tool {
        name: tool_name,
        class,
        decision,
        interruptible: object.switch("interruptible")?,
        ends_turn: object.switch("ends_turn")?,
        required: object
            .list("required")?
            .into_iter()
            .map(name)
            .collect::<Option<_>>()?,
    })
}

fn unfinished(value: &RawValue) -> Option<Unfinished> {
    let object = Object::read(value, &["id", "name", "started", "ok"])?;
    let id = object.name("id")?;
    let tool_name = object.name("name")?;
    let started = object.flag("started")?;
    // Only a call that started can have an outcome.
    let ok = match object.find("ok") {
        Some(value) if started => Some(json::flag(value)?),
        Some(_) => return None,
        None => None,
    };
    Some(Unfinished {
        id,
        name: tool_name,
        started,
        ok,
    })
}

/// The fields that place an input in the queue.
fn entry(object: &Object<'_>) -> Option<Input> {
    let id = object.name("id")?;
    let lane = match object.text("lane")? {
        "steering" => Lane::Steering,
        "aside" => Lane::Aside,
        "follow_up" => Lane::FollowUp,
        "continuation" => Lane::Continuation,
        _ => return None,
    };
    let source = match object.text("source")? {
        "operator" => Source::Operator,
        "runtime" => Source::Runtime,
        _ => return None,
    };
    Some(Input { id, lane, source })
}

fn open(body: &RawValue) -> Option<Event> {
    let object = Object::read(
        body,
        &[
            "tools",
            "hooks",
            "max_model_calls",
            "unfinished",
            "queued",
            "resume",
            "on_result",
            "mode",
        ],
    )?;
    // There is always a limit.
    let max_model_calls = u32::try_from(object.number("max_model_calls")?)
        .ok()
        .filter(|limit| (1..=1_000_000).contains(limit))?;
    let mut tools: Vec<Tool> = Vec::new();
    for item in json::items(object.find("tools")?, MAX_LIST)? {
        let tool = tool(item)?;
        if tools.iter().any(|existing| existing.name == tool.name) {
            return None;
        }
        tools.push(tool);
    }
    let mut config = Config {
        tools,
        max_model_calls,
        mode: object.find("mode").map_or(Some(Mode::Work), mode)?,
        ..Config::default()
    };
    for item in object.list("hooks")? {
        match json::text(item)? {
            "before_model" => config.before_model = true,
            "before_tool" => config.before_tool = true,
            "stop" => config.before_stop = true,
            _ => return None,
        }
    }
    let mut left: Vec<Unfinished> = Vec::new();
    for item in object.list("unfinished")? {
        let call = unfinished(item)?;
        // One call, one result row: an id may not be listed twice.
        if left.iter().any(|existing| existing.id == call.id) {
            return None;
        }
        left.push(call);
    }
    let mut queued: Vec<Input> = Vec::new();
    for item in object.list("queued")? {
        let input = entry(&Object::read(item, &["id", "lane", "source"])?)?;
        if queued.iter().any(|existing| existing.id == input.id) {
            return None;
        }
        queued.push(input);
    }
    Some(Event::Open {
        config,
        unfinished: left,
        queued,
        resume: object.switch("resume")?,
        on_result: object.switch("on_result")?,
    })
}

fn mode(value: &RawValue) -> Option<Mode> {
    match json::text(value)? {
        "work" => Some(Mode::Work),
        "plan" => Some(Mode::Plan),
        _ => None,
    }
}

fn mode_set(body: &RawValue) -> Option<Event> {
    let mode = mode(Object::read(body, &["mode"])?.find("mode")?)?;
    Some(Event::Mode { mode })
}

fn model_done(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["stop", "text", "calls", "usage"])?;
    let cut = match object.text("stop")? {
        "length" => true,
        "end" | "tool_use" | "other" => false,
        _ => return None,
    };
    let empty_text = match object.find("text") {
        Some(value) => json::string(value)?.is_empty(),
        None => true,
    };
    let calls = match object.find("calls") {
        Some(value) => calls(value)?,
        None => Vec::new(),
    };
    Some(Event::ModelDone {
        cut,
        empty_text,
        calls,
    })
}

fn input(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["id", "lane", "source", "content"])?;
    let input = entry(&object)?;
    // The content is the host's to keep. The turn needs only that there is some.
    object.find("content")?;
    Some(Event::Input(input))
}

fn model_error(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["message"])?;
    if let Some(message) = object.find("message") {
        json::string(message)?;
    }
    Some(Event::ModelError)
}

fn tool_result(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["id", "ok", "content"])?;
    let id = object.name("id")?;
    let ok = object.flag("ok")?;
    object.find("content")?;
    Some(Event::ToolResult { id, ok })
}

fn journal_ack(body: &RawValue) -> Option<Event> {
    let n = Object::read(body, &["n"])?.number("n")?;
    Some(Event::JournalAck { n })
}

fn approval(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["id", "approved"])?;
    Some(Event::Approval {
        id: object.name("id")?,
        approved: object.flag("approved")?,
    })
}

fn hook_result(body: &RawValue) -> Option<Event> {
    let object = Object::read(body, &["id", "stop", "args"])?;
    let id = match object.find("id") {
        Some(value) => Some(name(value)?),
        None => None,
    };
    let stop = object.flag("stop")?;
    let args = match object.find("args") {
        Some(value) => Some(args(value)?),
        None => None,
    };
    Some(Event::HookResult { id, stop, args })
}

enum Body<'a> {
    /// The type is not an event.
    UnknownType,
    Invalid,
    /// The event, and for a model delta its content as written.
    Event(Event, &'a str),
}

fn read_body<'a>(kind: &str, body: &'a RawValue) -> Body<'a> {
    let mut delta = "";
    let event = match kind {
        "open" => open(body),
        "input" => input(body),
        "model.delta" => Object::read(body, &["content"])
            .and_then(|object| object.find("content"))
            .filter(|content| content.get().len() <= MAX_DELTA)
            .map(|content| {
                delta = content.get();
                Event::ModelDelta
            }),
        "model.done" => model_done(body),
        "model.error" => model_error(body),
        "tool.result" => tool_result(body),
        "journal.ack" => journal_ack(body),
        "approval.answer" => approval(body),
        "hook.result" => hook_result(body),
        "mode" => mode_set(body),
        "cancel" => Object::read(body, &[]).map(|_| Event::Cancel),
        _ => return Body::UnknownType,
    };
    match event {
        Some(event) => Body::Event(event, delta),
        None => Body::Invalid,
    }
}

/// A list of `[start, end]` pairs, read no further than one past `most`: enough for
/// [`edit::check`] to say that it is too long for an edit.
fn spans(value: &RawValue, most: usize) -> Option<Vec<Span>> {
    json::items(value, usize::MAX)?
        .into_iter()
        .take(most.saturating_add(1))
        .map(|item| match json::items(item, 2)?.as_slice() {
            [start, end] => Some(Span {
                start: json::unsigned(start)?,
                end: json::unsigned(end)?,
            }),
            _ => None,
        })
        .collect()
}

/// Reads and decides the body of an `edit.check`, which is not an event of the turn.
fn edit_verdict(body: &RawValue) -> Option<Verdict> {
    let object = Object::read(body, &["lines", "shown", "edits"])?;
    let lines = object.number("lines")?;
    let shown = spans(object.find("shown")?, MAX_SHOWN)?;
    let edits = spans(object.find("edits")?, MAX_EDITS)?;
    Some(edit::check(lines, &shown, &edits))
}

// Writing to a `String` cannot fail, so the results of `write!` are dropped.

/// `"id":…,"name":…,"args":…`, without braces. Ids and names were read without a backslash, so
/// they are written between quotes as they are.
fn call_fields(out: &mut String, call: &Call) {
    let _ = write!(
        out,
        r#""id":"{}","name":"{}","args":{}"#,
        call.id, call.name, call.args.json
    );
}

fn list<T>(out: &mut String, items: &[T], mut item: impl FnMut(&mut String, &T)) {
    out.push('[');
    for (at, entry) in items.iter().enumerate() {
        if at > 0 {
            out.push(',');
        }
        item(out, entry);
    }
    out.push(']');
}

fn write_calls(out: &mut String, calls: &[Call]) {
    list(out, calls, |out, call| {
        out.push('{');
        call_fields(out, call);
        out.push('}');
    });
}

fn write_row(out: &mut String, row: &Row) {
    match row {
        Row::Input { id, lane, source } => {
            let lane = match lane {
                Lane::Steering => "steering",
                Lane::Aside => "aside",
                Lane::FollowUp => "follow_up",
                Lane::Continuation => "continuation",
            };
            let source = match source {
                Source::Operator => "operator",
                Source::Runtime => "runtime",
            };
            let _ = write!(
                out,
                r#"{{"row":"input","id":"{id}","lane":"{lane}","source":"{source}""#
            );
        }
        Row::Assistant { calls } => {
            out.push_str(r#"{"row":"assistant","calls":"#);
            write_calls(out, calls);
        }
        Row::Result { id, name, status } => {
            let _ = write!(out, r#"{{"row":"result","id":"{id}","name":"{name}","#);
            let _ = match status {
                Status::Ok => write!(out, r#""status":"ok""#),
                Status::Failed => write!(out, r#""status":"failed""#),
                Status::NotExecuted(why) => {
                    write!(out, r#""status":"not_executed","why":"{}""#, why.name())
                }
                Status::MayHaveHadEffects => write!(out, r#""status":"may_have_had_effects""#),
                Status::Unknown => write!(out, r#""status":"unknown""#),
            };
        }
        Row::Note { reason } => {
            let _ = write!(out, r#"{{"row":"note","reason":"{}""#, reason.name());
        }
    }
    out.push('}');
}

/// The type of an effect's frame and its body. `delta` is the content of the event's model delta.
fn write_effect(effect: &Effect, delta: &str) -> (&'static str, String) {
    let mut body = String::from("{");
    let kind = match effect {
        Effect::ModelRequest { number, nudge } => {
            let _ = write!(body, r#""call":{number},"nudge":{nudge}"#);
            "model.request"
        }
        Effect::ToolExecute { calls } => {
            body.push_str(r#""calls":"#);
            write_calls(&mut body, calls);
            "tool.execute"
        }
        Effect::ToolInterrupt { id } => {
            let _ = write!(body, r#""id":"{id}""#);
            "tool.interrupt"
        }
        Effect::ApprovalRequest { call } => {
            call_fields(&mut body, call);
            "approval.request"
        }
        Effect::HookInvoke { point } => {
            match point {
                Point::BeforeModel => body.push_str(r#""point":"before_model""#),
                Point::Stop => body.push_str(r#""point":"stop""#),
                Point::BeforeTool(call) => {
                    body.push_str(r#""point":"before_tool","#);
                    call_fields(&mut body, call);
                }
            }
            "hook.invoke"
        }
        Effect::Journal { n, rows } => {
            let _ = write!(body, r#""n":{n},"rows":"#);
            list(&mut body, rows, write_row);
            "journal.append"
        }
        Effect::EmitDelta => {
            body.push_str(r#""kind":"model.delta","content":"#);
            body.push_str(delta);
            "event.emit"
        }
        Effect::TurnEnd { reason, unadmitted } => {
            let _ = write!(
                body,
                r#""reason":"{}","completed":{},"unadmitted":"#,
                reason.name(),
                *reason == crate::turn::Reason::TextResponse
            );
            list(&mut body, unadmitted, |out, id| {
                let _ = write!(out, r#""{id}""#);
            });
            "turn.end"
        }
        Effect::Refused(why) => {
            let _ = write!(body, r#""reason":"{}""#, why.name());
            "error"
        }
    };
    body.push('}');
    (kind, body)
}

impl Session {
    /// A session whose turn is not open yet.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Answers one frame's payload.
    pub fn handle(&mut self, payload: &[u8]) -> Answer {
        if payload.len() > MAX_FRAME {
            return Answer::TooLarge(self.error("", Reason::FrameTooLarge));
        }
        let Some(root) = json::parse(payload) else {
            return self.one_error("", Reason::InvalidJson);
        };
        let envelope = match envelope(root) {
            Ok(envelope) => envelope,
            Err(Reject::Version) => {
                return Answer::Fatal(self.error("", Reason::UnsupportedVersion))
            }
            Err(Reject::Shape) => return self.one_error("", Reason::InvalidEnvelope),
        };
        match envelope.kind {
            "echo" => {
                if self.is_other_run(envelope.run_id) {
                    self.one_error(envelope.run_id, Reason::WrongRun)
                } else {
                    Answer::Echo
                }
            }
            "edit.check" => Answer::Reply(vec![self.edit_check(&envelope)]),
            _ => self.event(&envelope),
        }
    }

    /// An `error` frame. `run_id` is the content of a JSON string that the parser accepted, or
    /// empty.
    pub fn error(&mut self, run_id: &str, reason: Reason) -> Vec<u8> {
        self.refusal(run_id, reason.name())
    }

    fn one_error(&mut self, run_id: &str, reason: Reason) -> Answer {
        Answer::Reply(vec![self.error(run_id, reason)])
    }

    fn is_other_run(&self, run_id: &str) -> bool {
        self.run.as_deref().is_some_and(|run| run != run_id)
    }

    /// The planner's verdict on an edit. It neither needs a turn nor touches one.
    fn edit_check(&mut self, envelope: &Envelope<'_>) -> Vec<u8> {
        let run_id = envelope.run_id;
        match edit_verdict(envelope.body) {
            None => self.error(run_id, Reason::InvalidEvent),
            Some(Verdict::Accepted) => self.frame("edit.accepted", run_id, "{}"),
            Some(Verdict::Refused { why, edit, line }) => {
                let reason = match why {
                    edit::Why::NoEdits => "no_edits",
                    edit::Why::TooMany => "too_many",
                    edit::Why::OutOfRange => "out_of_range",
                    edit::Why::Unseen => "unseen_lines",
                    edit::Why::Overlap => "overlap",
                };
                let body = format!(r#"{{"reason":"{reason}","edit":{edit},"line":{line}}}"#);
                self.frame("edit.refused", run_id, &body)
            }
        }
    }

    fn event(&mut self, envelope: &Envelope<'_>) -> Answer {
        let run_id = envelope.run_id;
        let (event, delta) = match read_body(envelope.kind, envelope.body) {
            Body::UnknownType => return self.one_error(run_id, Reason::UnknownType),
            Body::Invalid => return self.one_error(run_id, Reason::InvalidEvent),
            Body::Event(event, delta) => (event, delta),
        };
        if self.is_other_run(run_id) {
            return self.one_error(run_id, Reason::WrongRun);
        }
        if self.run.is_none() && matches!(event, Event::Open { .. }) {
            self.run = Some(run_id.to_owned());
        }
        let effects = self.machine.step(event);
        let seq_before = self.seq;
        let mut frames = Vec::with_capacity(effects.len());
        for effect in &effects {
            let (kind, body) = write_effect(effect, delta);
            let frame = self.frame(kind, run_id, &body);
            // The limits on what an event may hold keep this from happening. If it ever did, the
            // frames built for this event are dropped unsent, so their seq numbers are handed
            // back: the error frame takes the next one and no number is skipped.
            if frame.len() > MAX_FRAME {
                self.seq = seq_before;
                return Answer::TooLarge(self.error(run_id, Reason::FrameTooLarge));
            }
            frames.push(frame);
        }
        Answer::Reply(frames)
    }

    fn refusal(&mut self, run_id: &str, name: &str) -> Vec<u8> {
        let body = format!(r#"{{"reason":"{name}"}}"#);
        self.frame("error", run_id, &body)
    }

    /// One frame of the core's own.
    fn frame(&mut self, kind: &str, run_id: &str, body: &str) -> Vec<u8> {
        let frame = format!(
            r#"{{"v":1,"seq":{},"type":"{kind}","run_id":"{run_id}","body":{body}}}"#,
            self.seq
        );
        self.seq = self.seq.saturating_add(1);
        frame.into_bytes()
    }
}
