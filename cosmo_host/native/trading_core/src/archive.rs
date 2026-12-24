//! Archive + replay.
//!
//! An archive is a JSONL file of canonical event lines plus a manifest
//! (event count + SHA-256 of the canonical bytes). Replay re-reads the
//! recorded source envelopes, re-parses them through the adapters, and
//! rebuilds the archive; because ingest timestamps travel with the
//! envelope and serialisation is deterministic, a rebuild reproduces the
//! original bytes — and therefore the original hash — exactly.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::event::MarketEvent;

/// Archive manifest. `sha256` is the hex SHA-256 of the archive's
/// canonical bytes (the exact JSONL content, trailing newline included).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Manifest {
    pub schema_version: u32,
    pub event_count: usize,
    pub sha256: String,
    pub first_event_ts: Option<i64>,
    pub last_event_ts: Option<i64>,
}

/// Canonical event order: by event timestamp, then source, instrument
/// and event id — a total order, so any input permutation of the same
/// event set yields the same archive.
pub fn canonical_order(events: &mut [MarketEvent]) {
    events.sort_by(|a, b| {
        a.event_ts
            .cmp(&b.event_ts)
            .then_with(|| a.source.cmp(&b.source))
            .then_with(|| a.instrument.cmp(&b.instrument))
            .then_with(|| a.event_id.cmp(&b.event_id))
    });
}

/// The canonical archive bytes for an already-ordered event slice:
/// one canonical JSON line per event, each line `\n`-terminated.
pub fn archive_bytes(ordered_events: &[MarketEvent]) -> String {
    let mut out = String::new();
    for ev in ordered_events {
        out.push_str(&ev.to_canonical_json());
        out.push('\n');
    }
    out
}

/// SHA-256 hex of a byte string.
pub fn sha256_hex(bytes: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes.as_bytes());
    format!("{:x}", hasher.finalize())
}

/// Build an archive from events in any order: canonicalise, serialise,
/// and produce the manifest.
pub fn build_archive(mut events: Vec<MarketEvent>) -> (String, Manifest) {
    canonical_order(&mut events);
    let bytes = archive_bytes(&events);
    let manifest = Manifest {
        schema_version: crate::event::SCHEMA_VERSION,
        event_count: events.len(),
        sha256: sha256_hex(&bytes),
        first_event_ts: events.first().map(|e| e.event_ts),
        last_event_ts: events.last().map(|e| e.event_ts),
    };
    (bytes, manifest)
}

/// Read an archive back into events (the replay read path).
pub fn read_archive(bytes: &str) -> Result<Vec<MarketEvent>, String> {
    let mut events = Vec::new();
    for (lineno, line) in bytes.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let ev: MarketEvent = serde_json::from_str(line)
            .map_err(|e| format!("archive line {}: {e}", lineno + 1))?;
        events.push(ev);
    }
    Ok(events)
}

/// Verify an archive against its manifest: event count and SHA-256 of
/// the canonical bytes must both match. This is the same check the
/// Elixir mirror performs host-side.
pub fn verify_archive(bytes: &str, manifest: &Manifest) -> Result<(), String> {
    let count = bytes.lines().filter(|l| !l.trim().is_empty()).count();
    if count != manifest.event_count {
        return Err(format!(
            "event count mismatch: manifest {}, archive {count}",
            manifest.event_count
        ));
    }
    let hash = sha256_hex(bytes);
    if hash != manifest.sha256 {
        return Err(format!(
            "sha256 mismatch: manifest {}, archive {hash}",
            manifest.sha256
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::{BlockData, PriceData};

    fn events() -> Vec<MarketEvent> {
        vec![
            MarketEvent::price_tick(
                "dia",
                "ethereum",
                "PLUME",
                1_798_111_800,
                8_000,
                PriceData {
                    price: "0.0088".to_string(),
                    quote: "USD".to_string(),
                    expo: None,
                    volume_24h: None,
                },
                1_798_111_799,
            ),
            MarketEvent::chain_block(
                "sqd_portal",
                "plume-mainnet",
                "PLUME",
                1_798_111_800,
                10_000,
                BlockData {
                    number: 7,
                    hash: "0xabc".to_string(),
                    parent_hash: None,
                    tx_count: 0,
                },
                1_798_111_000,
            ),
        ]
    }

    #[test]
    fn rebuild_reproduces_identical_bytes_and_hash() {
        let (bytes1, manifest1) = build_archive(events());
        // Replay from a shuffled copy of the same event set.
        let mut shuffled = events();
        shuffled.reverse();
        let (bytes2, manifest2) = build_archive(shuffled);
        assert_eq!(bytes1, bytes2);
        assert_eq!(manifest1, manifest2);
        assert_eq!(manifest1.event_count, 2);
        // And from the archive read back off disk form.
        let reread = read_archive(&bytes1).unwrap();
        let (bytes3, manifest3) = build_archive(reread);
        assert_eq!(bytes1, bytes3);
        assert_eq!(manifest1.sha256, manifest3.sha256);
    }

    #[test]
    fn verify_catches_tampering() {
        let (bytes, manifest) = build_archive(events());
        assert!(verify_archive(&bytes, &manifest).is_ok());
        let tampered = bytes.replace("0.0088", "0.0099");
        assert!(verify_archive(&tampered, &manifest).is_err());
        let truncated = bytes.lines().next().unwrap().to_string();
        assert!(verify_archive(&truncated, &manifest).is_err());
    }

    #[test]
    fn canonical_order_is_total() {
        let (bytes, _) = build_archive(events());
        let lines: Vec<&str> = bytes.lines().collect();
        // Block (earlier ts) precedes the tick.
        assert!(lines[0].contains("\"kind\":\"chain_block\""));
        assert!(lines[1].contains("\"kind\":\"price_tick\""));
    }
}
