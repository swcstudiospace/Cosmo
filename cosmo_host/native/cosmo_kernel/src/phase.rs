//! The phase of one unit of work as a pure state machine. A refused event changes nothing.
//! `landed` is terminal and is reached only from `active`, with evidence.
//!
//! Machine 1.2.0 (continuum edge-case fixes W1, EC-1/EC-8/EC-9): a sixth
//! phase, `orphaned` — the executor is gone; nobody chose to hold the node.
//! `active` carries a heartbeat lease (the lease itself lives in the host's
//! record, not in this pure machine): `EXPIRE` fires when it lapses
//! (active → orphaned), `ADOPT` re-seats an orphaned node under a new
//! holder, `STOP` closes any live phase into `held` with its origin
//! recorded, `TRANSFER` / `HEARTBEAT` / `REPARENT` are recorded self-steps
//! that change the holder, the lease or the parent without changing phase.

/// The phase of a unit of work.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum State {
    #[default]
    Proposed,
    Active,
    Gated,
    Held,
    Landed,
    Orphaned,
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
    Heartbeat,
    Expire,
    Adopt,
    Stop,
    Transfer,
    Reparent,
}

/// Where a held unit was, so that `Resume` can put it back.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Origin {
    #[default]
    None,
    Active,
    Gated,
    Orphaned,
    Proposed,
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
            State::Orphaned => "orphaned",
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
            "orphaned" => Some(State::Orphaned),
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
            "HEARTBEAT" => Some(Event::Heartbeat),
            "EXPIRE" => Some(Event::Expire),
            "ADOPT" => Some(Event::Adopt),
            "STOP" => Some(Event::Stop),
            "TRANSFER" => Some(Event::Transfer),
            "REPARENT" => Some(Event::Reparent),
            _ => None,
        }
    }

    /// The name on the wire.
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Event::Activate => "ACTIVATE",
            Event::Gate => "GATE",
            Event::GateApprove => "GATE_APPROVE",
            Event::GateReject => "GATE_REJECT",
            Event::Hold => "HOLD",
            Event::Block => "BLOCK",
            Event::Resume => "RESUME",
            Event::Repropose => "REPROPOSE",
            Event::Land => "LAND",
            Event::Heartbeat => "HEARTBEAT",
            Event::Expire => "EXPIRE",
            Event::Adopt => "ADOPT",
            Event::Stop => "STOP",
            Event::Transfer => "TRANSFER",
            Event::Reparent => "REPARENT",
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
            Origin::Orphaned => "orphaned",
            Origin::Proposed => "proposed",
        }
    }

    /// The origin with this wire name.
    #[must_use]
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "none" => Some(Origin::None),
            "active" => Some(Origin::Active),
            "gated" => Some(Origin::Gated),
            "orphaned" => Some(Origin::Orphaned),
            "proposed" => Some(Origin::Proposed),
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
        // The lease mechanic (1.2.0): renewal is a recorded self-step;
        // expiry orphans; adoption re-seats under a new holder.
        (State::Active, Event::Heartbeat) => Some((State::Active, Origin::None)),
        (State::Active, Event::Expire) => Some((State::Orphaned, Origin::None)),
        (State::Orphaned, Event::Adopt) => Some((State::Active, Origin::None)),
        (State::Orphaned, Event::Hold | Event::Block) => Some((State::Held, Origin::Orphaned)),
        // STOP closes any live phase into held, origin recorded. From
        // proposed the origin is proposed itself, so RESUME returns a
        // stopped proposal to proposed — never to active without an
        // ACTIVATE (review F-4 on PR #418).
        (State::Proposed, Event::Stop) => Some((State::Held, Origin::Proposed)),
        (State::Active, Event::Stop) => Some((State::Held, Origin::Active)),
        (State::Gated, Event::Stop) => Some((State::Held, Origin::Gated)),
        (State::Orphaned, Event::Stop) => Some((State::Held, Origin::Orphaned)),
        // Succession and reparenting are recorded self-steps: the phase
        // does not move, the holder / parent in the record does.
        (State::Active, Event::Transfer)
        | (State::Gated, Event::Transfer)
        | (State::Proposed, Event::Reparent)
        | (State::Active, Event::Reparent)
        | (State::Gated, Event::Reparent)
        | (State::Orphaned, Event::Reparent) => Some((state, Origin::None)),
        (State::Held, Event::Resume) => Some(match origin {
            Origin::Gated => (State::Gated, Origin::None),
            Origin::Orphaned => (State::Orphaned, Origin::None),
            Origin::Proposed => (State::Proposed, Origin::None),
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

#[cfg(test)]
mod tests {
    use super::*;

    fn step(state: &str, event: &str, origin: &str) -> Step {
        super::step(
            State::from_name(state).unwrap(),
            Event::from_name(event).unwrap(),
            Origin::from_name(origin).unwrap(),
            true,
        )
    }

    #[test]
    fn lease_expiry_orphans_and_adoption_reseats() {
        let s = step("active", "EXPIRE", "none");
        assert!(s.accepted && s.state == State::Orphaned);
        let s = step("orphaned", "ADOPT", "none");
        assert!(s.accepted && s.state == State::Active);
        // An orphaned node does not heartbeat, land or gate: nobody holds it.
        for event in ["HEARTBEAT", "LAND", "GATE", "ACTIVATE", "RESUME"] {
            assert!(!step("orphaned", event, "none").accepted, "{event}");
        }
    }

    #[test]
    fn stop_closes_any_live_phase_with_origin() {
        assert_eq!(step("proposed", "STOP", "none").origin, Origin::Proposed);
        // A stopped proposal resumes to proposed, never to active.
        let s = step("held", "RESUME", "proposed");
        assert!(s.accepted && s.state == State::Proposed);
        assert_eq!(step("active", "STOP", "none").origin, Origin::Active);
        assert_eq!(step("gated", "STOP", "none").origin, Origin::Gated);
        assert_eq!(step("orphaned", "STOP", "none").origin, Origin::Orphaned);
        for state in ["proposed", "active", "gated", "orphaned"] {
            let s = step(state, "STOP", "none");
            assert!(s.accepted && s.state == State::Held, "{state}");
        }
        assert!(!step("held", "STOP", "none").accepted);
        assert!(!step("landed", "STOP", "none").accepted);
    }

    #[test]
    fn hold_from_orphaned_resumes_to_orphaned() {
        let s = step("orphaned", "HOLD", "none");
        assert!(s.accepted && s.state == State::Held && s.origin == Origin::Orphaned);
        let s = step("held", "RESUME", "orphaned");
        assert!(s.accepted && s.state == State::Orphaned);
    }

    #[test]
    fn transfer_heartbeat_reparent_are_self_steps() {
        for (state, event) in [
            ("active", "TRANSFER"),
            ("gated", "TRANSFER"),
            ("active", "HEARTBEAT"),
            ("proposed", "REPARENT"),
            ("active", "REPARENT"),
            ("gated", "REPARENT"),
            ("orphaned", "REPARENT"),
        ] {
            let s = step(state, event, "none");
            assert!(s.accepted, "{state} {event}");
            assert_eq!(s.state, State::from_name(state).unwrap());
        }
        assert!(!step("held", "TRANSFER", "active").accepted);
        assert!(!step("landed", "REPARENT", "none").accepted);
        assert!(!step("gated", "HEARTBEAT", "none").accepted);
    }
}
