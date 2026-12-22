//! O-2 (oh-my-pi `pause.ts`) — the pause gate: a freeze switch the loop
//! polls at its action boundaries (before each model call and before
//! each tool call starts).
//!
//! Semantics ported from oh-my-pi's `AgentPauseGate` (MIT; see the
//! programme's port matrix, row O-2):
//!
//! - Two independent ways to engage: the **user pause** (one owner) and
//!   **holds** (refcounted; any subsystem may hold the gate without
//!   taking ownership of the user pause). The gate is engaged while
//!   either is present.
//! - Engaging never aborts anything: in-flight work runs to completion
//!   and loops park at the next boundary. This state machine models the
//!   gate itself; parking is the loop's side of the contract (see
//!   `turn_cycle.rs`, which consults a gate flag at its boundaries).
//! - `resume` releases only the user pause and reports how long the
//!   gate had been engaged; holds keep the gate engaged afterwards.
//! - A single run's cancellation never touches the gate (in the source
//!   an abort releases only that waiter's wait) — there is deliberately
//!   no per-run release operation here.
//! - Transitions are recorded in order; hosts subscribe by polling
//!   `transitions()` (the binding is pull-based, pyo3-contract.md §5).

use crate::types::now_seconds;

pub struct PauseGate {
    user_paused: bool,
    holds: usize,
    engaged_at: Option<f64>,
    transitions: Vec<bool>,
}

impl PauseGate {
    pub fn new() -> PauseGate {
        PauseGate {
            user_paused: false,
            holds: 0,
            engaged_at: None,
            transitions: Vec::new(),
        }
    }

    /// True while the gate is engaged (user pause or any hold).
    pub fn paused(&self) -> bool {
        self.user_paused || self.holds > 0
    }

    pub fn user_paused(&self) -> bool {
        self.user_paused
    }

    pub fn holds(&self) -> usize {
        self.holds
    }

    /// When the current engagement began (seconds since the epoch), or
    /// `None` while the gate is released.
    pub fn paused_at(&self) -> Option<f64> {
        if self.paused() {
            self.engaged_at
        } else {
            None
        }
    }

    /// Engage the user pause. Returns `false` when the user pause
    /// already exists (holds are a separate channel).
    pub fn pause(&mut self) -> bool {
        if self.user_paused {
            return false;
        }
        self.user_paused = true;
        self.engage();
        true
    }

    /// Release the user pause. Returns the engagement duration in
    /// seconds when a user pause existed, `None` otherwise. Holds are
    /// untouched: the gate may stay engaged after this call.
    pub fn resume(&mut self) -> Option<f64> {
        if !self.user_paused {
            return None;
        }
        self.user_paused = false;
        let duration = self.engaged_at.map(|at| now_seconds() - at);
        self.release_if_unheld();
        duration
    }

    /// Take an independent hold on the gate.
    pub fn hold(&mut self) {
        self.holds += 1;
        self.engage();
    }

    /// Release one hold. Returns `false` when no hold was outstanding.
    pub fn release_hold(&mut self) -> bool {
        if self.holds == 0 {
            return false;
        }
        self.holds -= 1;
        self.release_if_unheld();
        true
    }

    /// The engaged/released transition log, oldest first (`true` =
    /// engaged). Only actual flips are recorded.
    pub fn transitions(&self) -> &[bool] {
        &self.transitions
    }

    fn engage(&mut self) {
        if self.engaged_at.is_none() {
            self.engaged_at = Some(now_seconds());
            self.transitions.push(true);
        }
    }

    fn release_if_unheld(&mut self) {
        if !self.paused() && self.engaged_at.is_some() {
            self.engaged_at = None;
            self.transitions.push(false);
        }
    }
}

impl Default for PauseGate {
    fn default() -> Self {
        PauseGate::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_pause_round_trip() {
        let mut gate = PauseGate::new();
        assert!(!gate.paused());
        assert!(gate.pause());
        assert!(gate.paused());
        assert!(!gate.pause(), "second user pause is refused");
        let duration = gate.resume().expect("user pause existed");
        assert!(duration >= 0.0);
        assert!(!gate.paused());
        assert_eq!(gate.resume(), None);
        assert_eq!(gate.transitions(), &[true, false]);
    }

    #[test]
    fn holds_are_refcounted_and_independent() {
        let mut gate = PauseGate::new();
        gate.hold();
        gate.hold();
        assert!(gate.paused());
        assert!(gate.release_hold());
        assert!(gate.paused(), "one hold remains");
        assert!(gate.release_hold());
        assert!(!gate.paused());
        assert!(!gate.release_hold(), "underflow refused");
        assert_eq!(gate.transitions(), &[true, false]);
    }

    #[test]
    fn resume_releases_only_the_user_pause() {
        let mut gate = PauseGate::new();
        gate.hold();
        assert!(gate.pause());
        assert!(gate.resume().is_some());
        assert!(gate.paused(), "the hold keeps the gate engaged");
        assert_eq!(gate.transitions(), &[true], "no release transition yet");
        assert!(gate.release_hold());
        assert!(!gate.paused());
        assert_eq!(gate.transitions(), &[true, false]);
    }
}
