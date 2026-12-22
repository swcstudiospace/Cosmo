//! O-1 (oh-my-pi `agent-loop.ts`) — the turn-cycle driver: the
//! alternation of model steps and tool rounds that sits on top of the
//! queue mechanics in `loop_engine.rs`.
//!
//! Semantics ported from oh-my-pi's agent loop (MIT; port matrix row
//! O-1), reduced to a deterministic split-phase state machine in the
//! style Wave 3 set: the host asks for the next action, performs it
//! (a model call, one tool call), and reports the outcome. The rules
//! that make it the omp loop rather than a generic alternation:
//!
//! - **Steering is polled at the boundaries.** Before the first model
//!   call and after every model step, queued steering folds into the
//!   next turn. The host owns the queue; the driver owns the decision
//!   points (see `boundary`).
//! - **Steering stays parked until after the batch.** A model step
//!   that produced tool calls goes straight to the tool round — there
//!   is no boundary check between the model step and its tools, so
//!   steering can never split a response from its tool executions.
//! - **The stop decision happens only at a boundary**: a model step
//!   with no tool calls ends the cycle *unless* steering is pending
//!   (live user input forces another turn) or a follow-up is pending.
//! - **Abort leaves the steering queue intact.** This driver never
//!   consumes the queue, so an aborted cycle drops nothing the user
//!   sent. An abort during a tool round lets the already-started calls
//!   settle and skips the unstarted ones (counted in `skipped_tools`);
//!   side-effecting work is never hard-killed mid-call.
//! - **The pause gate is consulted at both action boundaries** (before
//!   each model call and before each tool call starts — omp's
//!   `pause.ts` polling points): while the gate is engaged the action
//!   is `Parked`, and in-flight work is unaffected.

use crate::errors::CoreError;

/// Where the cycle currently sits.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    /// The next action is a model call.
    NeedsModel,
    /// A model call is in flight.
    InModel,
    /// A tool round is in flight (calls pending/started).
    InTools,
    /// A model step produced no tool calls; the stop decision is owed.
    AtBoundary,
    /// The cycle ended normally.
    Stopped,
    /// The cycle was aborted.
    Aborted,
}

impl Phase {
    pub fn as_str(&self) -> &'static str {
        match self {
            Phase::NeedsModel => "needs_model",
            Phase::InModel => "in_model",
            Phase::InTools => "in_tools",
            Phase::AtBoundary => "at_boundary",
            Phase::Stopped => "stopped",
            Phase::Aborted => "aborted",
        }
    }
}

/// What the host should do next.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    CallModel,
    RunTool,
    /// Consult `TurnCycle::boundary` for the stop decision.
    Boundary,
    /// The pause gate is engaged; wait, then ask again.
    Parked,
    Stop,
    Aborted,
}

impl Action {
    pub fn as_str(&self) -> &'static str {
        match self {
            Action::CallModel => "call_model",
            Action::RunTool => "run_tool",
            Action::Boundary => "boundary",
            Action::Parked => "parked",
            Action::Stop => "stop",
            Action::Aborted => "aborted",
        }
    }
}

/// The boundary verdict.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BoundaryDecision {
    /// Steering or a follow-up forces another turn.
    Continue,
    /// Nothing pending: the cycle stops.
    Stop,
}

pub struct TurnCycle {
    phase: Phase,
    pending_tools: usize,
    started_tools: usize,
    settled_tools: usize,
    skipped_tools: usize,
    turns: usize,
    tool_rounds: usize,
    aborting: bool,
}

impl TurnCycle {
    pub fn new() -> TurnCycle {
        TurnCycle {
            phase: Phase::NeedsModel,
            pending_tools: 0,
            started_tools: 0,
            settled_tools: 0,
            skipped_tools: 0,
            turns: 0,
            tool_rounds: 0,
            aborting: false,
        }
    }

    pub fn phase(&self) -> Phase {
        self.phase
    }

    /// Model steps completed (each `model_done` is one turn).
    pub fn turns(&self) -> usize {
        self.turns
    }

    /// Tool rounds completed.
    pub fn tool_rounds(&self) -> usize {
        self.tool_rounds
    }

    /// Tool calls skipped because an abort landed mid-round.
    pub fn skipped_tools(&self) -> usize {
        self.skipped_tools
    }

    /// The next action. `gate_engaged` is the pause gate's state,
    /// consulted at the model and tool boundaries only.
    pub fn action(&self, gate_engaged: bool) -> Action {
        match self.phase {
            Phase::NeedsModel => {
                if gate_engaged {
                    Action::Parked
                } else {
                    Action::CallModel
                }
            }
            Phase::InModel => Action::CallModel, // in flight; host is inside it
            Phase::InTools => {
                if self.aborting {
                    if self.started_tools > self.settled_tools {
                        Action::RunTool // started calls still settling
                    } else {
                        Action::Aborted
                    }
                } else if gate_engaged && self.started_tools == self.settled_tools {
                    // Park before the *next* tool call starts; a call
                    // already started runs to completion.
                    Action::Parked
                } else {
                    Action::RunTool
                }
            }
            Phase::AtBoundary => Action::Boundary,
            Phase::Stopped => Action::Stop,
            Phase::Aborted => Action::Aborted,
        }
    }

    /// The host begins the model call `action` prescribed.
    pub fn model_started(&mut self) -> Result<(), CoreError> {
        match self.phase {
            Phase::NeedsModel => {
                self.phase = Phase::InModel;
                Ok(())
            }
            other => Err(CoreError::Runtime(format!(
                "model_started in phase {}",
                other.as_str()
            ))),
        }
    }

    /// The model call finished. `tool_calls` is how many tool calls the
    /// response carries: zero goes to the boundary (the stop decision);
    /// more go straight to the tool round — steering stays parked until
    /// after the batch. A pending abort wins over both.
    pub fn model_done(&mut self, tool_calls: usize) -> Result<(), CoreError> {
        if self.phase != Phase::InModel {
            return Err(CoreError::Runtime(format!(
                "model_done in phase {}",
                self.phase.as_str()
            )));
        }
        self.turns += 1;
        if self.aborting {
            self.phase = Phase::Aborted;
        } else if tool_calls > 0 {
            self.pending_tools = tool_calls;
            self.started_tools = 0;
            self.settled_tools = 0;
            self.phase = Phase::InTools;
        } else {
            self.phase = Phase::AtBoundary;
        }
        Ok(())
    }

    /// The stop decision, taken at the boundary with the host's queue
    /// state: steering (live user input) or a follow-up forces another
    /// turn; otherwise the cycle stops.
    pub fn boundary(
        &mut self,
        steering_pending: bool,
        followup_pending: bool,
    ) -> Result<BoundaryDecision, CoreError> {
        if self.phase != Phase::AtBoundary {
            return Err(CoreError::Runtime(format!(
                "boundary in phase {}",
                self.phase.as_str()
            )));
        }
        if self.aborting {
            self.phase = Phase::Aborted;
            return Ok(BoundaryDecision::Stop);
        }
        if steering_pending || followup_pending {
            self.phase = Phase::NeedsModel;
            Ok(BoundaryDecision::Continue)
        } else {
            self.phase = Phase::Stopped;
            Ok(BoundaryDecision::Stop)
        }
    }

    /// The host starts one tool call from the current round. Refused
    /// once an abort has landed: unstarted calls are skipped, never
    /// started (they are accounted by `tool_done` bookkeeping when the
    /// round closes — see `close_aborted_round`).
    pub fn tool_started(&mut self) -> Result<(), CoreError> {
        if self.phase != Phase::InTools {
            return Err(CoreError::Runtime(format!(
                "tool_started in phase {}",
                self.phase.as_str()
            )));
        }
        if self.aborting {
            return Err(CoreError::Runtime(
                "tool_started after abort: unstarted calls are skipped".to_string(),
            ));
        }
        if self.started_tools >= self.pending_tools {
            return Err(CoreError::Runtime(
                "tool_started beyond the round's call count".to_string(),
            ));
        }
        self.started_tools += 1;
        Ok(())
    }

    /// One started tool call settled. When every call in the round has
    /// settled, the round closes: back to the model (the loop always
    /// returns to the model after a batch), or to `Aborted` when an
    /// abort landed mid-round — the unstarted calls are then counted
    /// as skipped.
    pub fn tool_done(&mut self) -> Result<(), CoreError> {
        if self.phase != Phase::InTools {
            return Err(CoreError::Runtime(format!(
                "tool_done in phase {}",
                self.phase.as_str()
            )));
        }
        if self.settled_tools >= self.started_tools {
            return Err(CoreError::Runtime(
                "tool_done with no started call outstanding".to_string(),
            ));
        }
        self.settled_tools += 1;
        if self.aborting {
            if self.settled_tools == self.started_tools {
                self.skipped_tools += self.pending_tools - self.started_tools;
                self.phase = Phase::Aborted;
            }
        } else if self.settled_tools == self.pending_tools {
            self.tool_rounds += 1;
            self.phase = Phase::NeedsModel;
        }
        Ok(())
    }

    /// Abort the cycle. In-flight work is not hard-killed: a model call
    /// unwinds to `model_done`, started tool calls settle through
    /// `tool_done`; the phase reaches `Aborted` when the in-flight unit
    /// closes. With nothing in flight the abort is immediate. The
    /// steering queue is never touched.
    pub fn abort(&mut self) {
        match self.phase {
            Phase::Stopped | Phase::Aborted => {}
            Phase::NeedsModel | Phase::AtBoundary => {
                self.aborting = true;
                self.phase = Phase::Aborted;
            }
            Phase::InModel | Phase::InTools => {
                self.aborting = true;
            }
        }
    }

    pub fn is_terminal(&self) -> bool {
        matches!(self.phase, Phase::Stopped | Phase::Aborted)
    }
}

impl Default for TurnCycle {
    fn default() -> Self {
        TurnCycle::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn to_tools(cycle: &mut TurnCycle, calls: usize) {
        assert_eq!(cycle.action(false), Action::CallModel);
        cycle.model_started().unwrap();
        cycle.model_done(calls).unwrap();
    }

    #[test]
    fn plain_turn_stops_at_the_boundary() {
        let mut cycle = TurnCycle::new();
        to_tools(&mut cycle, 0);
        assert_eq!(cycle.phase(), Phase::AtBoundary);
        assert_eq!(cycle.action(false), Action::Boundary);
        assert_eq!(cycle.boundary(false, false).unwrap(), BoundaryDecision::Stop);
        assert_eq!(cycle.phase(), Phase::Stopped);
        assert_eq!(cycle.action(false), Action::Stop);
        assert_eq!(cycle.turns(), 1);
    }

    #[test]
    fn steering_forces_another_turn_at_the_boundary() {
        let mut cycle = TurnCycle::new();
        to_tools(&mut cycle, 0);
        assert_eq!(cycle.boundary(true, false).unwrap(), BoundaryDecision::Continue);
        assert_eq!(cycle.phase(), Phase::NeedsModel);
        to_tools(&mut cycle, 0);
        assert_eq!(cycle.boundary(false, true).unwrap(), BoundaryDecision::Continue);
        to_tools(&mut cycle, 0);
        assert_eq!(cycle.boundary(false, false).unwrap(), BoundaryDecision::Stop);
        assert_eq!(cycle.turns(), 3);
    }

    #[test]
    fn tool_round_returns_to_the_model() {
        let mut cycle = TurnCycle::new();
        to_tools(&mut cycle, 2);
        assert_eq!(cycle.phase(), Phase::InTools);
        cycle.tool_started().unwrap();
        cycle.tool_started().unwrap();
        cycle.tool_done().unwrap();
        assert_eq!(cycle.phase(), Phase::InTools, "round still open");
        cycle.tool_done().unwrap();
        assert_eq!(cycle.phase(), Phase::NeedsModel);
        assert_eq!(cycle.tool_rounds(), 1);
    }

    #[test]
    fn abort_mid_round_settles_started_and_skips_unstarted() {
        let mut cycle = TurnCycle::new();
        to_tools(&mut cycle, 3);
        cycle.tool_started().unwrap();
        cycle.abort();
        assert!(cycle.tool_started().is_err(), "no new starts after abort");
        cycle.tool_done().unwrap();
        assert_eq!(cycle.phase(), Phase::Aborted);
        assert_eq!(cycle.skipped_tools(), 2);
        assert_eq!(cycle.action(false), Action::Aborted);
    }

    #[test]
    fn abort_during_model_lands_at_model_done() {
        let mut cycle = TurnCycle::new();
        cycle.model_started().unwrap();
        cycle.abort();
        cycle.model_done(5).unwrap();
        assert_eq!(cycle.phase(), Phase::Aborted);
    }

    #[test]
    fn gate_parks_at_boundaries_but_not_mid_call() {
        let mut cycle = TurnCycle::new();
        assert_eq!(cycle.action(true), Action::Parked);
        to_tools(&mut cycle, 2);
        cycle.tool_started().unwrap();
        // One call started, none settled: the gate does not park the
        // in-flight call; it parks the *next* start.
        assert_eq!(cycle.action(true), Action::RunTool);
        cycle.tool_done().unwrap();
        assert_eq!(cycle.action(true), Action::Parked);
        assert_eq!(cycle.action(false), Action::RunTool);
    }

    #[test]
    fn out_of_phase_reports_are_refused() {
        let mut cycle = TurnCycle::new();
        assert!(cycle.model_done(0).is_err());
        assert!(cycle.tool_done().is_err());
        assert!(cycle.boundary(false, false).is_err());
    }
}
