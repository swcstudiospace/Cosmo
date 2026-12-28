//! Origin: wanda
//!
//! The turn loop as a pure state machine. [`Machine::step`] takes one event and gives the effects
//! that follow. The same events always give the same effects. It holds no message text and no tool
//! output: rows name them by id, and the host has the bytes.
//!
//! Each handler takes the phase that the event found and gives the phase that follows, and adds its
//! effects to the ones that `step` returns.

pub mod edit;
pub mod policy;
mod types;

pub use types::{
    Args, Call, Class, Config, Decision, Effect, Event, Input, Lane, Mode, Point, Reason, Refusal,
    Row, Source, Status, Tool, Unfinished, Why,
};

/// The most inputs that may wait for their turn boundary.
pub const MAX_QUEUE: usize = 256;
/// The most bytes of arguments in one batch, so that the frames that repeat them stay in bounds.
pub const MAX_ARGS: usize = 524_288;
/// Replies cut for length, in a row, after which the turn ends.
const MAX_CUTS: u32 = 3;
/// How often a reply with neither text nor calls is asked for again.
const MAX_NUDGES: u32 = 2;
/// A batch that was asked for this often in a row already is not run.
const MAX_REPEATS: u32 = 2;

/// Where one call of the batch is.
#[derive(Clone, Copy, Debug)]
enum State {
    Waiting,
    /// An approval was asked for.
    Asking,
    /// It may run once its segment has no question open.
    Ready,
    Running,
    /// Its wait is being ended.
    Interrupting,
    Done(Status),
}

#[derive(Clone, Debug)]
struct Slot {
    call: Call,
    state: State,
}

/// What a call asked for, to tell a repeated batch.
#[derive(Clone, Debug, PartialEq, Eq)]
struct Asked {
    name: String,
    args: String,
}

/// What to do once the journal has the rows.
#[derive(Clone, Debug)]
enum Then {
    Model,
    Tools(Vec<Slot>),
    /// The step is over. It had calls or it did not.
    AfterStep(bool),
    End(Reason),
    Wait,
    /// The model has yet to answer the rows.
    Resume,
}

#[derive(Clone, Debug, Default)]
enum Phase {
    #[default]
    New,
    Idle,
    Journalling {
        n: u64,
        then: Then,
    },
    ModelHook,
    Model,
    Preparing {
        slots: Vec<Slot>,
        at: usize,
    },
    Tools(Vec<Slot>),
    StopHook {
        calls: bool,
    },
    Ended,
}

/// The lanes that are admitted together.
#[derive(Clone, Copy)]
enum Wave {
    Now,
    FollowUp,
    Continuation,
}

fn belongs(lane: Lane, wave: Wave) -> bool {
    match wave {
        Wave::Now => matches!(lane, Lane::Steering | Lane::Aside),
        Wave::FollowUp => lane == Lane::FollowUp,
        Wave::Continuation => lane == Lane::Continuation,
    }
}

/// The arguments without the white space between their tokens, so that spacing alone does not make
/// two batches differ.
fn compact(json: &str) -> String {
    let mut out = String::with_capacity(json.len());
    let mut quoted = false;
    let mut escaped = false;
    for character in json.chars() {
        if quoted {
            if escaped {
                escaped = false;
            } else if character == '\\' {
                escaped = true;
            } else if character == '"' {
                quoted = false;
            }
            out.push(character);
        } else if !matches!(character, ' ' | '\t' | '\n' | '\r') {
            quoted = character == '"';
            out.push(character);
        }
    }
    out
}

/// Whether the arguments are an object with every name that the tool requires.
fn fits(tool: &Tool, args: &Args) -> bool {
    args.keys
        .as_ref()
        .is_some_and(|keys| tool.required.iter().all(|wanted| keys.contains(wanted)))
}

fn in_flight(slots: &[Slot]) -> bool {
    slots.iter().any(|slot| {
        matches!(
            slot.state,
            State::Asking | State::Ready | State::Running | State::Interrupting
        )
    })
}

fn calls_of(slots: &[Slot]) -> Vec<Call> {
    slots.iter().map(|slot| slot.call.clone()).collect()
}

/// Adds one result row for each call, in the order of the calls.
fn add_results(rows: &mut Vec<Row>, slots: &[Slot]) {
    rows.extend(slots.iter().map(|slot| {
        // Every caller has settled every slot. A slot that was not settled would have run nothing
        // that is known, so it is reported as such.
        let status = match slot.state {
            State::Done(status) => status,
            State::Waiting | State::Asking | State::Ready => Status::NotExecuted(Why::Cancelled),
            State::Running | State::Interrupting => Status::MayHaveHadEffects,
        };
        Row::Result {
            id: slot.call.id.clone(),
            name: slot.call.name.clone(),
            status,
        }
    }));
}

/// The state of one turn.
#[derive(Clone, Debug, Default)]
pub struct Machine {
    config: Config,
    phase: Phase,
    queue: Vec<Input>,
    next_n: u64,
    model_calls: u32,
    /// A cancel came while the journal was being written.
    cancelled: bool,
    /// The last row is a result, and a turn may not end on one.
    on_result: bool,
    cuts: u32,
    nudges: u32,
    previous: Vec<Asked>,
    repeats: u32,
    effects: Vec<Effect>,
}

impl Machine {
    /// A turn that is not open yet.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Takes one event and gives the effects that follow from it, in the order to carry them out.
    pub fn step(&mut self, event: Event) -> Vec<Effect> {
        let phase = std::mem::replace(&mut self.phase, Phase::Ended);
        self.phase = self.on(phase, event);
        std::mem::take(&mut self.effects)
    }

    fn on(&mut self, phase: Phase, event: Event) -> Phase {
        match phase {
            Phase::New => match event {
                Event::Open {
                    config,
                    unfinished,
                    queued,
                    resume,
                    on_result,
                } => self.open(config, unfinished, queued, resume, on_result),
                _ => self.refuse(Refusal::NotOpen, Phase::New),
            },
            Phase::Ended => self.refuse(Refusal::TurnOver, Phase::Ended),
            phase => match event {
                Event::Open { .. } => self.refuse(Refusal::AlreadyOpen, phase),
                Event::Input(input) => self.input(phase, input),
                Event::Cancel => self.cancel(phase),
                Event::Mode { mode } => {
                    // What was refused in one mode may be asked for again in the other.
                    if mode != self.config.mode {
                        self.forget_batches();
                    }
                    self.config.mode = mode;
                    phase
                }
                Event::JournalAck { n } => self.ack(phase, n),
                Event::ModelDelta => match phase {
                    Phase::Model => {
                        self.effects.push(Effect::EmitDelta);
                        Phase::Model
                    }
                    other => self.refuse(Refusal::Unexpected, other),
                },
                Event::ModelDone {
                    cut,
                    empty_text,
                    calls,
                } => match phase {
                    Phase::Model => self.reply(cut, empty_text, calls),
                    other => self.refuse(Refusal::Unexpected, other),
                },
                Event::ModelError => match phase {
                    Phase::Model => self.end(Reason::ProviderFailed),
                    other => self.refuse(Refusal::Unexpected, other),
                },
                Event::HookResult { id, stop, args } => self.hook(phase, id.as_deref(), stop, args),
                Event::Approval { id, approved } => self.approval(phase, &id, approved),
                Event::ToolResult { id, ok } => self.result(phase, &id, ok),
            },
        }
    }

    fn refuse(&mut self, why: Refusal, phase: Phase) -> Phase {
        self.effects.push(Effect::Refused(why));
        phase
    }

    fn open(
        &mut self,
        config: Config,
        unfinished: Vec<Unfinished>,
        queued: Vec<Input>,
        resume: bool,
        on_result: bool,
    ) -> Phase {
        self.config = config;
        // An earlier process may have journalled the results and no more. If this turn ends before
        // the model answers them, it still has to write the closing note.
        self.on_result = on_result;
        // The queue is whole before anything is admitted, so that each input waits for its lane.
        // The protocol takes at most MAX_QUEUE, each id once, so none is refused here.
        for input in queued {
            self.enqueue(input);
        }
        if unfinished.is_empty() {
            return if resume {
                self.resume()
            } else {
                self.start_idle()
            };
        }
        // What an earlier process left without a result is reported, and never run by itself.
        let rows = unfinished
            .into_iter()
            .map(|call| {
                let status = match call.ok {
                    Some(true) => Status::Ok,
                    Some(false) => Status::Failed,
                    None if call.started => Status::Unknown,
                    None => Status::NotExecuted(Why::Skipped),
                };
                Row::Result {
                    id: call.id,
                    name: call.name,
                    status,
                }
            })
            .collect();
        self.on_result = true;
        self.journal(rows, if resume { Then::Resume } else { Then::Wait })
    }

    /// Asks the model to answer what is already journalled, with any steering that waits.
    fn resume(&mut self) -> Phase {
        let rows = self.admit(Wave::Now);
        self.start_model(rows)
    }

    fn journal(&mut self, rows: Vec<Row>, then: Then) -> Phase {
        let n = self.next_n;
        self.next_n = n.saturating_add(1);
        self.effects.push(Effect::Journal { n, rows });
        Phase::Journalling { n, then }
    }

    fn input(&mut self, phase: Phase, input: Input) -> Phase {
        let lane = input.lane;
        if !self.enqueue(input) {
            return self.refuse(Refusal::QueueFull, phase);
        }
        match phase {
            Phase::Idle => self.start_idle(),
            Phase::Tools(mut slots) => {
                if belongs(lane, Wave::Now) {
                    self.interrupt(&mut slots);
                }
                Phase::Tools(slots)
            }
            other => other,
        }
    }

    /// Queues an input. A later one with the same id takes the place of the earlier one.
    fn enqueue(&mut self, input: Input) -> bool {
        // A refusal changes nothing: a full queue that holds no such id refuses the new input
        // before the queue is touched, so every queued input keeps its place.
        let held = self.queue.iter().any(|other| other.id == input.id);
        if !held && self.queue.len() >= MAX_QUEUE {
            return false;
        }
        self.queue.retain(|other| other.id != input.id);
        self.queue.push(input);
        true
    }

    /// Takes a wave's inputs off the queue, as the rows that admit them.
    fn admit(&mut self, wave: Wave) -> Vec<Row> {
        let mut rows = Vec::new();
        for input in std::mem::take(&mut self.queue) {
            if belongs(input.lane, wave) {
                let Input { id, lane, source } = input;
                // The operator has spoken: a batch that they ask for again is not a loop.
                if source == Source::Operator {
                    self.forget_batches();
                }
                rows.push(Row::Input { id, lane, source });
            } else {
                self.queue.push(input);
            }
        }
        rows
    }

    /// Admits the first wave that has inputs, or waits for one.
    fn start_idle(&mut self) -> Phase {
        let mut rows = self.admit(Wave::Now);
        if rows.is_empty() {
            rows = self.admit(Wave::FollowUp);
        }
        if rows.is_empty() {
            rows = self.admit(Wave::Continuation);
        }
        if rows.is_empty() {
            return Phase::Idle;
        }
        self.start_model(rows)
    }

    fn start_model(&mut self, rows: Vec<Row>) -> Phase {
        if rows.is_empty() {
            return self.model();
        }
        self.on_result = false;
        self.journal(rows, Then::Model)
    }

    fn model(&mut self) -> Phase {
        if self.model_calls >= self.config.max_model_calls {
            return self.end(Reason::IterationLimit);
        }
        if self.config.before_model {
            self.effects.push(Effect::HookInvoke {
                point: Point::BeforeModel,
            });
            return Phase::ModelHook;
        }
        self.request()
    }

    fn request(&mut self) -> Phase {
        self.model_calls = self.model_calls.saturating_add(1);
        self.effects.push(Effect::ModelRequest {
            number: self.model_calls,
            nudge: self.nudges > 0,
        });
        Phase::Model
    }

    fn reply(&mut self, cut: bool, empty_text: bool, calls: Vec<Call>) -> Phase {
        if calls.is_empty() {
            // With no calls to report as not run, a reply cut for length ends the turn.
            if cut {
                self.on_result = false;
                return self.journal(
                    vec![Row::Assistant { calls }],
                    Then::End(Reason::OutputLimit),
                );
            }
            if empty_text {
                if self.nudges >= MAX_NUDGES {
                    return self.end(Reason::IncompleteResponse);
                }
                self.nudges = self.nudges.saturating_add(1);
                return self.model();
            }
            self.nudges = 0;
            self.cuts = 0;
            self.forget_batches();
            self.on_result = false;
            return self.journal(vec![Row::Assistant { calls }], Then::AfterStep(false));
        }
        self.nudges = 0;
        if cut {
            // A reply cut for length runs none of its calls.
            self.cuts = self.cuts.saturating_add(1);
            self.forget_batches();
            let slots = self.plan(calls, true);
            let mut rows = vec![Row::Assistant {
                calls: calls_of(&slots),
            }];
            add_results(&mut rows, &slots);
            self.on_result = true;
            let then = if self.cuts >= MAX_CUTS {
                Then::End(Reason::OutputLimit)
            } else {
                Then::AfterStep(true)
            };
            return self.journal(rows, then);
        }
        self.cuts = 0;
        let slots = self.plan(calls, false);
        if self.config.before_tool {
            return self.prepare(slots, 0);
        }
        self.commit(slots)
    }

    fn forget_batches(&mut self) {
        self.previous.clear();
        self.repeats = 0;
    }

    /// Notes the batch as it would run, after any hook, and says whether it came too often in a
    /// row.
    fn repeated(&mut self, slots: &[Slot]) -> bool {
        let batch: Vec<Asked> = slots
            .iter()
            .map(|slot| Asked {
                name: slot.call.name.clone(),
                args: compact(&slot.call.args.json),
            })
            .collect();
        if batch == self.previous {
            self.repeats = self.repeats.saturating_add(1);
        } else {
            self.previous = batch;
            self.repeats = 0;
        }
        self.repeats >= MAX_REPEATS
    }

    /// What the policy says about a call of `tool` now.
    fn verdict(&self, tool: &Tool) -> Decision {
        policy::resolve(tool.class, tool.decision, self.config.mode)
    }

    fn tool(&self, name: &str) -> Option<&Tool> {
        self.config.tools.iter().find(|tool| tool.name == name)
    }

    /// Makes one slot for each call, and settles the ones that can never run.
    fn plan(&self, calls: Vec<Call>, cut: bool) -> Vec<Slot> {
        let mut slots: Vec<Slot> = Vec::with_capacity(calls.len());
        for call in calls {
            let state = if cut {
                State::Done(Status::NotExecuted(Why::ReplyCut))
            } else if slots.iter().any(|slot| slot.call.id == call.id) {
                State::Done(Status::NotExecuted(Why::BadArguments))
            } else if self.tool(&call.name).is_none() {
                State::Done(Status::NotExecuted(Why::UnknownTool))
            } else {
                State::Waiting
            };
            slots.push(Slot { call, state });
        }
        slots
    }

    /// Asks the hook about the next call from `at` on that may still run.
    fn prepare(&mut self, slots: Vec<Slot>, at: usize) -> Phase {
        let next = slots
            .iter()
            .enumerate()
            .skip(at)
            .find(|(_, slot)| matches!(slot.state, State::Waiting));
        match next {
            Some((at, slot)) => {
                self.effects.push(Effect::HookInvoke {
                    point: Point::BeforeTool(slot.call.clone()),
                });
                Phase::Preparing { slots, at }
            }
            None => self.commit(slots),
        }
    }

    /// Validates and judges the calls as they will run, then journals them before any starts.
    fn commit(&mut self, mut slots: Vec<Slot>) -> Phase {
        let repeated = self.repeated(&slots);
        for slot in &mut slots {
            if !matches!(slot.state, State::Waiting) {
                continue;
            }
            let why = match self.tool(&slot.call.name) {
                None => Some(Why::UnknownTool),
                Some(_) if repeated => Some(Why::Repeated),
                Some(tool) if !fits(tool, &slot.call.args) => Some(Why::BadArguments),
                Some(tool) if self.verdict(tool) == Decision::Deny => Some(Why::Denied),
                Some(_) => None,
            };
            if let Some(why) = why {
                slot.state = State::Done(Status::NotExecuted(why));
            }
        }
        self.on_result = false;
        let rows = vec![Row::Assistant {
            calls: calls_of(&slots),
        }];
        self.journal(rows, Then::Tools(slots))
    }

    fn ack(&mut self, phase: Phase, n: u64) -> Phase {
        let then = match phase {
            Phase::Journalling { n: wanted, then } => {
                if n != wanted {
                    return self.refuse(Refusal::WrongAck, Phase::Journalling { n: wanted, then });
                }
                then
            }
            other => return self.refuse(Refusal::Unexpected, other),
        };
        match then {
            Then::End(reason) => self.end(reason),
            Then::Tools(slots) if self.cancelled => self.abandon(&slots),
            Then::Tools(slots) => self.run(slots),
            _ if self.cancelled => self.end(Reason::Interrupted),
            Then::Model => self.model(),
            Then::AfterStep(calls) => self.after_step(calls),
            Then::Resume => self.resume(),
            Then::Wait => self.start_idle(),
        }
    }

    /// Starts the next segment of the batch: one call, or the calls in a row that only read.
    fn run(&mut self, mut slots: Vec<Slot>) -> Phase {
        if self.turn_tool_ran(&slots) {
            for slot in &mut slots {
                if matches!(slot.state, State::Waiting) {
                    slot.state = State::Done(Status::NotExecuted(Why::Skipped));
                }
            }
        }
        let mut started = false;
        for slot in &mut slots {
            if !matches!(slot.state, State::Waiting) {
                continue;
            }
            let Some(tool) = self.tool(&slot.call.name) else {
                slot.state = State::Done(Status::NotExecuted(Why::UnknownTool));
                continue;
            };
            let read = tool.class == Class::Read;
            let verdict = self.verdict(tool);
            let ends = tool.ends_turn;
            // The mode changed after the batch was judged.
            if verdict == Decision::Deny {
                slot.state = State::Done(Status::NotExecuted(Why::Denied));
                continue;
            }
            if started && !read {
                break;
            }
            if verdict == Decision::Ask {
                slot.state = State::Asking;
                self.effects.push(Effect::ApprovalRequest {
                    call: slot.call.clone(),
                });
            } else {
                slot.state = State::Ready;
            }
            started = true;
            // A call that may end the turn closes its segment, so that what follows it can still
            // be skipped.
            if !read || ends {
                break;
            }
        }
        if !started {
            return self.finish(&slots);
        }
        self.launch(&mut slots);
        Phase::Tools(slots)
    }

    /// Runs the calls that are ready, once no question is open.
    fn launch(&mut self, slots: &mut [Slot]) {
        if slots.iter().any(|slot| matches!(slot.state, State::Asking)) {
            return;
        }
        let mut calls = Vec::new();
        for slot in slots.iter_mut() {
            if matches!(slot.state, State::Ready) {
                slot.state = State::Running;
                calls.push(slot.call.clone());
            }
        }
        if calls.is_empty() {
            return;
        }
        self.effects.push(Effect::ToolExecute { calls });
        // Steering that is already queued does not wait behind a wait that starts now.
        if self
            .queue
            .iter()
            .any(|input| belongs(input.lane, Wave::Now))
        {
            self.interrupt(slots);
        }
    }

    /// Goes on after a call of the segment was answered.
    fn advance(&mut self, mut slots: Vec<Slot>) -> Phase {
        self.launch(&mut slots);
        if in_flight(&slots) {
            Phase::Tools(slots)
        } else {
            self.run(slots)
        }
    }

    fn turn_tool_ran(&self, slots: &[Slot]) -> bool {
        slots.iter().any(|slot| {
            matches!(slot.state, State::Done(Status::Ok))
                && self
                    .tool(&slot.call.name)
                    .is_some_and(|tool| tool.ends_turn)
        })
    }

    /// Journals the batch's results, in the order in which the model asked.
    fn finish(&mut self, slots: &[Slot]) -> Phase {
        let then = if self.turn_tool_ran(slots) {
            Then::End(Reason::TextResponse)
        } else {
            Then::AfterStep(true)
        };
        let mut rows = Vec::with_capacity(slots.len());
        add_results(&mut rows, slots);
        self.on_result = true;
        self.journal(rows, then)
    }

    fn approval(&mut self, phase: Phase, id: &str, approved: bool) -> Phase {
        match phase {
            Phase::Tools(mut slots) => {
                let asked = slots
                    .iter_mut()
                    .find(|slot| matches!(slot.state, State::Asking) && slot.call.id == id);
                let Some(slot) = asked else {
                    return self.refuse(Refusal::UnknownCall, Phase::Tools(slots));
                };
                // An approval does not outlive the mode that it was asked in.
                let still = self
                    .tool(&slot.call.name)
                    .is_some_and(|tool| self.verdict(tool) != Decision::Deny);
                slot.state = if approved && still {
                    State::Ready
                } else {
                    State::Done(Status::NotExecuted(Why::Denied))
                };
                self.advance(slots)
            }
            other => self.refuse(Refusal::Unexpected, other),
        }
    }

    fn result(&mut self, phase: Phase, id: &str, ok: bool) -> Phase {
        match phase {
            Phase::Tools(mut slots) => {
                let running = slots.iter_mut().find(|slot| {
                    matches!(slot.state, State::Running | State::Interrupting) && slot.call.id == id
                });
                let Some(slot) = running else {
                    return self.refuse(Refusal::UnknownCall, Phase::Tools(slots));
                };
                slot.state = State::Done(if ok { Status::Ok } else { Status::Failed });
                self.advance(slots)
            }
            other => self.refuse(Refusal::Unexpected, other),
        }
    }

    /// Ends the waits that steering may end. A tool that can change something is never cut.
    fn interrupt(&mut self, slots: &mut [Slot]) {
        for slot in slots {
            if !matches!(slot.state, State::Running) {
                continue;
            }
            let waits = self
                .tool(&slot.call.name)
                .is_some_and(|tool| tool.interruptible && tool.class == Class::Read);
            if waits {
                slot.state = State::Interrupting;
                self.effects.push(Effect::ToolInterrupt {
                    id: slot.call.id.clone(),
                });
            }
        }
    }

    /// `id` names the call that a `before_tool` answer is for, so that an answer sent twice or late
    /// is not applied to the next call. The other hooks are about no call.
    fn hook(&mut self, phase: Phase, id: Option<&str>, stop: bool, args: Option<Args>) -> Phase {
        match phase {
            Phase::ModelHook | Phase::StopHook { .. } if id.is_some() => {
                self.refuse(Refusal::UnknownCall, phase)
            }
            Phase::ModelHook | Phase::StopHook { .. } if stop => self.end(Reason::StoppedByHook),
            Phase::ModelHook => self.request(),
            Phase::StopHook { calls } => self.continue_after(calls),
            Phase::Preparing { mut slots, at } => {
                let asked =
                    id.is_some_and(|id| slots.get(at).is_some_and(|slot| slot.call.id == id));
                if !asked {
                    return self.refuse(Refusal::UnknownCall, Phase::Preparing { slots, at });
                }
                let total = slots.iter().fold(0usize, |bytes, slot| {
                    bytes.saturating_add(slot.call.args.json.len())
                });
                if let Some(slot) = slots.get_mut(at) {
                    if let Some(args) = args {
                        // A rewrite that would take the batch past its limit is not taken up.
                        let others = total.saturating_sub(slot.call.args.json.len());
                        if others.saturating_add(args.json.len()) > MAX_ARGS {
                            slot.state = State::Done(Status::NotExecuted(Why::BadArguments));
                        } else {
                            slot.call.args = args;
                        }
                    }
                    if stop && matches!(slot.state, State::Waiting) {
                        slot.state = State::Done(Status::NotExecuted(Why::Denied));
                    }
                }
                self.prepare(slots, at.saturating_add(1))
            }
            other => self.refuse(Refusal::Unexpected, other),
        }
    }

    fn after_step(&mut self, calls: bool) -> Phase {
        if self.config.before_stop {
            self.effects.push(Effect::HookInvoke { point: Point::Stop });
            return Phase::StopHook { calls };
        }
        self.continue_after(calls)
    }

    /// The step boundary: admit what waits for it, or end the turn when nothing is left.
    fn continue_after(&mut self, calls: bool) -> Phase {
        let mut rows = self.admit(Wave::Now);
        if calls || !rows.is_empty() {
            return self.start_model(rows);
        }
        rows = self.admit(Wave::FollowUp);
        if rows.is_empty() {
            rows = self.admit(Wave::Continuation);
        }
        if rows.is_empty() {
            return self.end(Reason::TextResponse);
        }
        self.start_model(rows)
    }

    fn cancel(&mut self, phase: Phase) -> Phase {
        match phase {
            Phase::Journalling { n, then } => {
                self.cancelled = true;
                Phase::Journalling { n, then }
            }
            // The reply is not journalled yet: its row and its results go in together.
            Phase::Preparing { mut slots, .. } => {
                for slot in &mut slots {
                    if matches!(slot.state, State::Waiting) {
                        slot.state = State::Done(Status::NotExecuted(Why::Cancelled));
                    }
                }
                let mut rows = vec![Row::Assistant {
                    calls: calls_of(&slots),
                }];
                add_results(&mut rows, &slots);
                self.on_result = true;
                self.journal(rows, Then::End(Reason::Interrupted))
            }
            Phase::Tools(slots) => self.abandon(&slots),
            _ => self.end(Reason::Interrupted),
        }
    }

    /// Cancels a batch whose reply is journalled.
    fn abandon(&mut self, slots: &[Slot]) -> Phase {
        let mut rows = Vec::with_capacity(slots.len());
        add_results(&mut rows, slots);
        self.on_result = true;
        self.journal(rows, Then::End(Reason::Interrupted))
    }

    fn end(&mut self, reason: Reason) -> Phase {
        if self.on_result {
            self.on_result = false;
            return self.journal(vec![Row::Note { reason }], Then::End(reason));
        }
        // What was never admitted stays in the host's queue.
        let unadmitted = self.queue.iter().map(|input| input.id.clone()).collect();
        self.effects.push(Effect::TurnEnd { reason, unadmitted });
        Phase::Ended
    }
}
