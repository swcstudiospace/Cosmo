//! The phase of one unit of work as a pure state machine. A refused event changes nothing.
//! `landed` is terminal and is reached only from `active`, with evidence.

/// The phase of a unit of work.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum State {
    #[default]
    Proposed,
    Active,
    Gated,
    Held,
    Landed,
}

/// What may happen to a unit of work.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event {
    Activate,
    Gate,
    GateApprove,
    GateReject,
    Hold,
    Block,
    Resume,
    Repropose,
    Land,
}

/// Where a held unit was, so that `Resume` can put it back.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Origin {
    #[default]
    None,
    Active,
    Gated,
}

/// The result of one step.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Step {
    pub accepted: bool,
    pub state: State,
    pub origin: Origin,
}

impl State {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            State::Proposed => "proposed",
            State::Active => "active",
            State::Gated => "gated",
            State::Held => "held",
            State::Landed => "landed",
        }
    }

    /// The state with this wire name.
    #[must_use]
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "proposed" => Some(State::Proposed),
            "active" => Some(State::Active),
            "gated" => Some(State::Gated),
            "held" => Some(State::Held),
            "landed" => Some(State::Landed),
            _ => None,
        }
    }
}

impl Event {
    /// The event with this wire name.
    #[must_use]
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "ACTIVATE" => Some(Event::Activate),
            "GATE" => Some(Event::Gate),
            "GATE_APPROVE" => Some(Event::GateApprove),
            "GATE_REJECT" => Some(Event::GateReject),
            "HOLD" => Some(Event::Hold),
            "BLOCK" => Some(Event::Block),
            "RESUME" => Some(Event::Resume),
            "REPROPOSE" => Some(Event::Repropose),
            "LAND" => Some(Event::Land),
            _ => None,
        }
    }
}

impl Origin {
    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Origin::None => "none",
            Origin::Active => "active",
            Origin::Gated => "gated",
        }
    }

    /// The origin with this wire name.
    #[must_use]
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "none" => Some(Origin::None),
            "active" => Some(Origin::Active),
            "gated" => Some(Origin::Gated),
            _ => None,
        }
    }
}

/// The phase that follows `state` on `event`.
#[must_use]
pub fn step(state: State, event: Event, origin: Origin, evidence: bool) -> Step {
    let next = match (state, event) {
        (State::Proposed, Event::Activate) | (State::Gated, Event::GateApprove) => {
            Some((State::Active, Origin::None))
        }
        (State::Active, Event::Gate) => Some((State::Gated, Origin::None)),
        (State::Active, Event::Land) if evidence => Some((State::Landed, Origin::None)),
        (State::Active, Event::Hold | Event::Block) => Some((State::Held, Origin::Active)),
        (State::Gated, Event::GateReject | Event::Hold | Event::Block) => {
            Some((State::Held, Origin::Gated))
        }
        (State::Held, Event::Resume) => Some(match origin {
            Origin::Gated => (State::Gated, Origin::None),
            Origin::Active | Origin::None => (State::Active, Origin::None),
        }),
        (State::Held, Event::Repropose) => Some((State::Proposed, Origin::None)),
        _ => None,
    };
    match next {
        Some((state, origin)) => Step {
            accepted: true,
            state,
            origin,
        },
        None => Step {
            accepted: false,
            state,
            origin,
        },
    }
}
