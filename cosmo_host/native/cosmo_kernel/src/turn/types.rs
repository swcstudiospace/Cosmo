//! Origin: wanda
//!
//! What goes into the turn loop and what comes out of it.

/// Which wave of admissions an input waits for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lane {
    Steering,
    Aside,
    FollowUp,
    Continuation,
}

/// Who queued an input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Operator,
    Runtime,
}

/// What a tool can change.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Class {
    Read,
    Write,
    Execute,
    External,
}

/// Whether calls that change something may run at all.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Mode {
    #[default]
    Work,
    /// Only what reads runs.
    Plan,
}

/// What the policy says about a call.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Decision {
    Allow,
    Ask,
    Deny,
}

/// One tool that the model may call.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tool {
    pub name: String,
    pub class: Class,
    /// What the host declared, if it did. `policy::resolve` says what it comes to.
    pub decision: Option<Decision>,
    /// Its wait may be ended by steering, if it also only reads.
    pub interruptible: bool,
    /// Once it has run and succeeded, the turn ends. It never runs beside the calls after it.
    pub ends_turn: bool,
    /// The names that its arguments must have.
    pub required: Vec<String>,
}

/// What one turn is opened with.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Config {
    pub tools: Vec<Tool>,
    pub before_model: bool,
    pub before_tool: bool,
    pub before_stop: bool,
    /// The most requests to the model in one turn.
    pub max_model_calls: u32,
    pub mode: Mode,
}

/// The arguments of a call: the JSON as the model or a hook wrote it, and the names in it if it is
/// an object. What is journalled, approved and executed is this same JSON.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Args {
    pub json: String,
    pub keys: Option<Vec<String>>,
}

/// One tool call of a reply.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Call {
    pub id: String,
    pub name: String,
    pub args: Args,
}

/// A call that an earlier process journalled and left without a result.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Unfinished {
    pub id: String,
    pub name: String,
    pub started: bool,
    /// Whether it succeeded, when the host recorded that before the process ended.
    pub ok: Option<bool>,
}

/// Something queued for the turn. The host keeps its content.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Input {
    pub id: String,
    pub lane: Lane,
    pub source: Source,
}

/// What the host tells the turn.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    /// `queued` is what the host still holds for the session, `resume` says that the model has not
    /// yet answered the last rows, and `on_result` that the last of them is a result.
    Open {
        config: Config,
        unfinished: Vec<Unfinished>,
        queued: Vec<Input>,
        resume: bool,
        on_result: bool,
    },
    Input(Input),
    ModelDelta,
    ModelDone {
        cut: bool,
        empty_text: bool,
        calls: Vec<Call>,
    },
    ModelError,
    ToolResult {
        id: String,
        ok: bool,
    },
    JournalAck {
        n: u64,
    },
    Approval {
        id: String,
        approved: bool,
    },
    HookResult {
        id: Option<String>,
        stop: bool,
        args: Option<Args>,
    },
    /// The operator changed the mode. It holds for every call that has not started.
    Mode {
        mode: Mode,
    },
    Cancel,
}

/// Why a turn ended. The set is closed. Only `TextResponse` counts as completed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    TextResponse,
    Interrupted,
    StoppedByHook,
    BudgetExhausted,
    IterationLimit,
    OutputLimit,
    IncompleteResponse,
    PolicyRefused,
    ApprovalRefused,
    ProviderFailed,
    GoalCompleted,
    GoalPaused,
    GoalBudgetExhausted,
    GoalStale,
}

impl Reason {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Reason::TextResponse => "text_response",
            Reason::Interrupted => "interrupted",
            Reason::StoppedByHook => "stopped_by_hook",
            Reason::BudgetExhausted => "budget_exhausted",
            Reason::IterationLimit => "iteration_limit",
            Reason::OutputLimit => "output_limit",
            Reason::IncompleteResponse => "incomplete_response",
            Reason::PolicyRefused => "policy_refused",
            Reason::ApprovalRefused => "approval_refused",
            Reason::ProviderFailed => "provider_failed",
            Reason::GoalCompleted => "goal_completed",
            Reason::GoalPaused => "goal_paused",
            Reason::GoalBudgetExhausted => "goal_budget_exhausted",
            Reason::GoalStale => "goal_stale",
        }
    }
}

/// Why a call did not run.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Why {
    Denied,
    UnknownTool,
    BadArguments,
    Cancelled,
    Skipped,
    ReplyCut,
    Repeated,
}

impl Why {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Why::Denied => "denied",
            Why::UnknownTool => "unknown_tool",
            Why::BadArguments => "bad_arguments",
            Why::Cancelled => "cancelled",
            Why::Skipped => "skipped",
            Why::ReplyCut => "reply_cut",
            Why::Repeated => "repeated",
        }
    }
}

/// How a call ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Ok,
    Failed,
    NotExecuted(Why),
    /// It started and was cut.
    MayHaveHadEffects,
    /// It started in a process that is gone. It is never run again by itself.
    Unknown,
}

/// One journal row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    Input {
        id: String,
        lane: Lane,
        source: Source,
    },
    Assistant {
        calls: Vec<Call>,
    },
    Result {
        id: String,
        name: String,
        status: Status,
    },
    /// Closes a turn that would otherwise end on a result.
    Note {
        reason: Reason,
    },
}

/// Where a hook is asked.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Point {
    BeforeModel,
    BeforeTool(Call),
    Stop,
}

/// Why an event was refused. The turn goes on as it was.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refusal {
    NotOpen,
    AlreadyOpen,
    TurnOver,
    Unexpected,
    UnknownCall,
    WrongAck,
    QueueFull,
}

impl Refusal {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Refusal::NotOpen => "not_open",
            Refusal::AlreadyOpen => "already_open",
            Refusal::TurnOver => "turn_over",
            Refusal::Unexpected => "unexpected_event",
            Refusal::UnknownCall => "unknown_call",
            Refusal::WrongAck => "wrong_ack",
            Refusal::QueueFull => "queue_full",
        }
    }
}

/// What the turn asks of the host.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    ModelRequest {
        number: u32,
        nudge: bool,
    },
    ToolExecute {
        calls: Vec<Call>,
    },
    ToolInterrupt {
        id: String,
    },
    ApprovalRequest {
        call: Call,
    },
    HookInvoke {
        point: Point,
    },
    /// The host answers with `JournalAck` once the rows are durable. Nothing that depends on them is
    /// asked for before that.
    Journal {
        n: u64,
        rows: Vec<Row>,
    },
    /// Pass the delta of this event on. Nothing waits for it.
    EmitDelta,
    TurnEnd {
        reason: Reason,
        unadmitted: Vec<String>,
    },
    Refused(Refusal),
}
