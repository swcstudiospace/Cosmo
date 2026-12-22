//! O-2 (oh-my-pi `live-steering.ts`) — the live steering channel: the
//! agent side of provider live steering, where a provider that can put
//! user input into the response it is streaming pulls queued steering
//! mid-flight.
//!
//! Semantics ported from oh-my-pi's `LiveSteeringChannel` (MIT; port
//! matrix row O-2), as a pure state machine over message texts:
//!
//! - A claim takes the currently queued batch out of the queue. The
//!   claim settles **exactly once**: `accept` records the batch as
//!   delivered (in queue order); `reject` defers it. Settling an
//!   unknown or already-settled claim is refused.
//! - Deferred messages are always queued **after** accepted ones, and
//!   once anything has been deferred, no further live claims are
//!   possible — later input must follow the deferred batch at the next
//!   boundary, or the user's messages would be reordered.
//! - The host drains `accepted` (what the model actually saw, recorded
//!   right after the response) and `deferred` (injected at the next
//!   boundary like ordinary steering) explicitly.
//! - Conversion of a claimed batch to the provider's shape can fail in
//!   the source; that failure path *is* `reject` (the batch defers).

pub struct LiveSteerChannel {
    queue: Vec<String>,
    accepted: Vec<String>,
    deferred: Vec<String>,
    outstanding: Option<(u64, Vec<String>)>,
    next_claim: u64,
}

impl LiveSteerChannel {
    pub fn new() -> LiveSteerChannel {
        LiveSteerChannel {
            queue: Vec::new(),
            accepted: Vec::new(),
            deferred: Vec::new(),
            outstanding: None,
            next_claim: 1,
        }
    }

    /// Queue steering messages (in order) for live delivery.
    pub fn enqueue(&mut self, messages: Vec<String>) {
        self.queue.extend(messages);
    }

    pub fn queued_len(&self) -> usize {
        self.queue.len()
    }

    pub fn accepted_len(&self) -> usize {
        self.accepted.len()
    }

    pub fn deferred_len(&self) -> usize {
        self.deferred.len()
    }

    /// Whether a live claim may be attempted: nothing deferred, no
    /// claim outstanding. (The source's `wait` also blocks once input
    /// is deferred — delivering later input live would reorder it.)
    pub fn can_claim(&self) -> bool {
        self.deferred.is_empty() && self.outstanding.is_none()
    }

    /// Take the queued batch as an outstanding claim. Returns the claim
    /// id and the batch, or `None` when claims are closed or the queue
    /// is empty.
    pub fn begin_claim(&mut self) -> Option<(u64, Vec<String>)> {
        if !self.can_claim() || self.queue.is_empty() {
            return None;
        }
        let batch = std::mem::take(&mut self.queue);
        let id = self.next_claim;
        self.next_claim += 1;
        self.outstanding = Some((id, batch.clone()));
        Some((id, batch))
    }

    /// Settle a claim as delivered: the batch joins `accepted`.
    pub fn accept(&mut self, claim: u64) -> bool {
        self.settle(claim, true)
    }

    /// Settle a claim as not delivered: the batch joins `deferred`.
    pub fn reject(&mut self, claim: u64) -> bool {
        self.settle(claim, false)
    }

    fn settle(&mut self, claim: u64, delivered: bool) -> bool {
        let Some((id, batch)) = self.outstanding.take() else {
            return false;
        };
        if id != claim {
            self.outstanding = Some((id, batch));
            return false;
        }
        if delivered {
            self.accepted.extend(batch);
        } else {
            self.deferred.extend(batch);
        }
        true
    }

    /// Drain the accepted batches (what the model saw), in order.
    pub fn take_accepted(&mut self) -> Vec<String> {
        std::mem::take(&mut self.accepted)
    }

    /// Drain the deferred batches for boundary injection, in order.
    pub fn take_deferred(&mut self) -> Vec<String> {
        std::mem::take(&mut self.deferred)
    }
}

impl Default for LiveSteerChannel {
    fn default() -> Self {
        LiveSteerChannel::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn batch(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn accept_records_delivery_in_order() {
        let mut ch = LiveSteerChannel::new();
        ch.enqueue(batch(&["a", "b"]));
        let (id, claimed) = ch.begin_claim().expect("claim");
        assert_eq!(claimed, batch(&["a", "b"]));
        assert!(ch.accept(id));
        assert_eq!(ch.take_accepted(), batch(&["a", "b"]));
        assert_eq!(ch.deferred_len(), 0);
    }

    #[test]
    fn settle_is_exactly_once() {
        let mut ch = LiveSteerChannel::new();
        ch.enqueue(batch(&["x"]));
        let (id, _) = ch.begin_claim().expect("claim");
        assert!(ch.accept(id));
        assert!(!ch.accept(id), "second settle refused");
        assert!(!ch.reject(id), "cross settle refused");
    }

    #[test]
    fn reject_defers_and_closes_live_claims() {
        let mut ch = LiveSteerChannel::new();
        ch.enqueue(batch(&["first"]));
        let (id, _) = ch.begin_claim().expect("claim");
        assert!(ch.reject(id));
        ch.enqueue(batch(&["second"]));
        assert!(!ch.can_claim(), "deferred input blocks later live claims");
        assert_eq!(ch.begin_claim(), None);
        assert_eq!(ch.take_deferred(), batch(&["first"]));
        assert!(ch.can_claim(), "draining the deferral reopens claims");
    }

    #[test]
    fn empty_queue_claims_nothing() {
        let mut ch = LiveSteerChannel::new();
        assert_eq!(ch.begin_claim(), None);
        assert!(ch.can_claim());
    }

    #[test]
    fn wrong_claim_id_does_not_settle() {
        let mut ch = LiveSteerChannel::new();
        ch.enqueue(batch(&["x"]));
        let (id, _) = ch.begin_claim().expect("claim");
        assert!(!ch.accept(id + 99));
        assert!(ch.accept(id), "the real claim is still outstanding");
    }
}
