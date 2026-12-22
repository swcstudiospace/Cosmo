//! R3 event-log semantics, shared with the Python fallback log.

use omega_core::types::AgentEvent;
use omega_core::EventLog;
use serde_json::Map;

fn ev(kind: &str) -> AgentEvent {
    AgentEvent::new(kind, "run-1", Map::new())
}

#[test]
fn sequences_start_at_one_and_cursor_tracks_appends() {
    let mut log = EventLog::new(0);
    assert_eq!(log.cursor(), 0);
    assert_eq!(log.append(ev("a")), 1);
    assert_eq!(log.append(ev("b")), 2);
    assert_eq!(log.cursor(), 2);
    let drained = log.drain(0, None);
    let kinds: Vec<_> = drained.iter().map(|(_, e)| e.kind.as_str()).collect();
    assert_eq!(kinds, ["a", "b"]);
}

#[test]
fn drain_honours_after_seq_and_max() {
    let mut log = EventLog::new(0);
    for kind in ["a", "b", "c", "d"] {
        log.append(ev(kind));
    }
    let page = log.drain(1, Some(2));
    let seqs: Vec<_> = page.iter().map(|(s, _)| *s).collect();
    assert_eq!(seqs, [2, 3]);
    let rest = log.drain(3, None);
    assert_eq!(rest.len(), 1);
    assert_eq!(rest[0].1.kind, "d");
}

#[test]
fn bounded_log_evicts_oldest_and_counts_drops() {
    let mut log = EventLog::new(2);
    log.append(ev("a"));
    log.append(ev("b"));
    log.append(ev("c"));
    assert_eq!(log.dropped_count(), 1);
    assert_eq!(log.cursor(), 3);
    let drained = log.drain(0, None);
    let kinds: Vec<_> = drained.iter().map(|(_, e)| e.kind.as_str()).collect();
    assert_eq!(kinds, ["b", "c"]);
}
