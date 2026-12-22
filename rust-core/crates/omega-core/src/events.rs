//! R3 — in-process event machinery: an ordered event log with sequence
//! numbers and cursor reads.
//!
//! Ordering, buffering and backpressure live here (architecture.md R3);
//! transport stays in Python. Semantics are shared with the list-backed
//! fallback in `omega_prime/native/fallback.py`:
//!
//! - sequence numbers start at 1 and never repeat;
//! - `capacity == 0` means unbounded;
//! - with a positive capacity, appending past it evicts the oldest event
//!   and increments the dropped counter (the cursor still advances, so a
//!   reader polling from a stale cursor sees a gap, never a replay).

use std::collections::VecDeque;

use crate::types::AgentEvent;

#[derive(Debug, Clone)]
pub struct EventLog {
    capacity: usize,
    events: VecDeque<(u64, AgentEvent)>,
    next_seq: u64,
    dropped: u64,
}

impl EventLog {
    pub fn new(capacity: usize) -> EventLog {
        EventLog {
            capacity,
            events: VecDeque::new(),
            next_seq: 1,
            dropped: 0,
        }
    }

    /// Append one event; returns its sequence number.
    pub fn append(&mut self, event: AgentEvent) -> u64 {
        let seq = self.next_seq;
        self.next_seq += 1;
        if self.capacity > 0 {
            while self.events.len() >= self.capacity {
                self.events.pop_front();
                self.dropped += 1;
            }
        }
        self.events.push_back((seq, event));
        seq
    }

    /// Events with `seq > after_seq`, oldest first, at most `max` of them
    /// (all of them when `max` is `None`).
    pub fn drain(&self, after_seq: u64, max: Option<usize>) -> Vec<(u64, AgentEvent)> {
        let mut out = Vec::new();
        for (seq, event) in &self.events {
            if *seq <= after_seq {
                continue;
            }
            if let Some(limit) = max {
                if out.len() >= limit {
                    break;
                }
            }
            out.push((*seq, event.clone()));
        }
        out
    }

    /// Sequence number of the most recently appended event (0 when empty).
    pub fn cursor(&self) -> u64 {
        self.next_seq - 1
    }

    /// How many events a bounded log has evicted.
    pub fn dropped_count(&self) -> u64 {
        self.dropped
    }

    pub fn len(&self) -> usize {
        self.events.len()
    }

    pub fn is_empty(&self) -> bool {
        self.events.is_empty()
    }
}

impl Default for EventLog {
    fn default() -> Self {
        EventLog::new(0)
    }
}
