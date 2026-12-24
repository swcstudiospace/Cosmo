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

/// Per-source fetch completeness attestation, recorded in the manifest
/// (PR #246 finding F-6). An archive is only as trustworthy as the
/// fetches that produced it: this records, per source, how much was
/// expected, how much was received, and whether the fetch was complete
/// (all chunks landed, no failed fetch, counts matching) — so an
/// incomplete sample can never be laundered into a "verified" archive
/// by a self-consistent hash alone.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceCompleteness {
    /// Adapter/source name (`sqd_portal`, `dia`, `pyth_hermes`, …).
    pub source: String,
    /// Units the fetch set out to obtain (blocks, ticks, feeds), when the
    /// fetch plan fixes a count in advance.
    pub expected: Option<usize>,
    /// Units actually received and parsed into events (for SQD: blocks).
    pub received: usize,
    /// True only when the fetch fully succeeded: every chunk landed,
    /// the payload parsed, and received matches expected where an
    /// expected count exists.
    pub complete: bool,
    /// Human-readable fetch record: HTTP status, chunk counts,
    /// attempts/retries, or the failure that made the source incomplete.
    pub detail: String,
}

/// Archive manifest. `sha256` is the hex SHA-256 of the archive's
/// canonical bytes (the exact JSONL content, trailing newline included).
///
/// `verified` is the completeness verdict (F-6): it is true only when a
/// completeness attestation is present, every source in it is complete,
/// and the archive's chain events contain no block gaps. A manifest
/// built without attestation — or over an incomplete fetch — carries
/// `verified: false`; the hash attests the bytes, never the fetch.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Manifest {
    pub schema_version: u32,
    pub event_count: usize,
    pub sha256: String,
    pub first_event_ts: Option<i64>,
    pub last_event_ts: Option<i64>,
    /// Completeness verdict — see the struct doc. Defaults to `false`
    /// when deserialising a pre-F-6 manifest, which is the safe reading:
    /// an old manifest attested nothing about its fetches.
    #[serde(default)]
    pub verified: bool,
    /// Per-source fetch completeness attestation. Empty for archives
    /// built without one (which are therefore never `verified`).
    #[serde(default)]
    pub completeness: Vec<SourceCompleteness>,
}

/// Canonical event order: by event timestamp, then source, instrument
/// and event id, with the event's full canonical JSON as the final
/// tie-breaker — a total order, so any input permutation of the same
/// event set yields the same archive.
///
/// The JSON tie-breaker is load-bearing (PR #246 finding F-1): the
/// `price_tick` event id is derived from (source, instrument, event_ts)
/// only, so two ticks from the same source+instrument at the same
/// timestamp — differing in chain or price — tie on every named key.
/// Without a final total tie-breaker their relative order (and thus the
/// archive bytes and hash) would depend on the input permutation.
pub fn canonical_order(events: &mut [MarketEvent]) {
    events.sort_by(|a, b| {
        a.event_ts
            .cmp(&b.event_ts)
            .then_with(|| a.source.cmp(&b.source))
            .then_with(|| a.instrument.cmp(&b.instrument))
            .then_with(|| a.event_id.cmp(&b.event_id))
            .then_with(|| a.to_canonical_json().cmp(&b.to_canonical_json()))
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
/// and produce the manifest. No completeness attestation is attached,
/// so the manifest is never `verified` (F-6) — use
/// [`build_archive_with_completeness`] when fetch outcomes are known.
pub fn build_archive(events: Vec<MarketEvent>) -> (String, Manifest) {
    build_archive_with_completeness(events, Vec::new())
}

/// Build an archive with a per-source completeness attestation (F-6).
/// The manifest is `verified` only when the attestation is non-empty,
/// every source in it is complete, and the events contain no block gap
/// in any chain's block sequence.
pub fn build_archive_with_completeness(
    mut events: Vec<MarketEvent>,
    completeness: Vec<SourceCompleteness>,
) -> (String, Manifest) {
    canonical_order(&mut events);
    let bytes = archive_bytes(&events);
    let has_block_gap = !crate::quality::check_block_gaps(&events).is_empty();
    let verified = !completeness.is_empty()
        && completeness.iter().all(|c| c.complete)
        && !has_block_gap;
    let manifest = Manifest {
        schema_version: crate::event::SCHEMA_VERSION,
        event_count: events.len(),
        sha256: sha256_hex(&bytes),
        first_event_ts: events.first().map(|e| e.event_ts),
        last_event_ts: events.last().map(|e| e.event_ts),
        verified,
        completeness,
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
    // F-6: a manifest claiming `verified` must back the claim — a
    // non-empty, all-complete attestation and no block gaps in the
    // archive itself. (A manifest that does not claim verified needs no
    // such backing; the claim is what is being policed.)
    if manifest.verified {
        if manifest.completeness.is_empty()
            || manifest.completeness.iter().any(|c| !c.complete)
        {
            return Err(
                "manifest claims verified but its completeness attestation is \
                 missing or incomplete"
                    .to_string(),
            );
        }
        let events = read_archive(bytes)?;
        if !crate::quality::check_block_gaps(&events).is_empty() {
            return Err(
                "manifest claims verified but the archive contains block gaps".to_string(),
            );
        }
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

    fn tick(chain: &str, price: &str) -> MarketEvent {
        MarketEvent::price_tick(
            "pyth_hermes",
            chain,
            "PLUME",
            1_798_111_800,
            9_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: Some(-8),
                volume_24h: None,
            },
            1_798_111_799,
        )
    }

    /// Regression (F-1): two price ticks sharing (event_ts, source,
    /// instrument, event_id) — the id is derived from exactly those
    /// fields — but differing in chain/price must order identically
    /// under any input permutation. Before the fix their order followed
    /// the input order, so the same event set hashed differently.
    #[test]
    fn f1_canonical_order_total_for_ticks_sharing_event_id() {
        let a = tick("ethereum", "0.0090");
        let b = tick("plume-mainnet", "0.0088");
        assert_eq!(a.event_id, b.event_id);
        assert_eq!(a.event_ts, b.event_ts);
        let (bytes_ab, manifest_ab) = build_archive(vec![a.clone(), b.clone()]);
        let (bytes_ba, manifest_ba) = build_archive(vec![b, a]);
        assert_eq!(bytes_ab, bytes_ba);
        assert_eq!(manifest_ab.sha256, manifest_ba.sha256);
        // The order is the canonical-JSON order, pinned explicitly.
        let lines: Vec<&str> = bytes_ab.lines().collect();
        assert!(lines[0].contains("\"chain\":\"ethereum\""), "got: {}", lines[0]);
        assert!(lines[1].contains("\"chain\":\"plume-mainnet\""));
    }

    fn attestation(complete: bool) -> Vec<SourceCompleteness> {
        vec![SourceCompleteness {
            source: "dia".to_string(),
            expected: Some(1),
            received: 1,
            complete,
            detail: "http 200".to_string(),
        }]
    }

    /// Regression (F-6): an archive built with no completeness
    /// attestation must not claim to be verified — before the fix the
    /// manifest carried no completeness notion at all, so a
    /// self-consistent hash was the only (launderable) trust signal.
    #[test]
    fn f6_unattested_archive_is_not_verified() {
        let (_, manifest) = build_archive(events());
        assert!(!manifest.verified);
        assert!(manifest.completeness.is_empty());
    }

    #[test]
    fn f6_complete_attestation_marks_verified() {
        let (bytes, manifest) =
            build_archive_with_completeness(events(), attestation(true));
        assert!(manifest.verified);
        assert!(verify_archive(&bytes, &manifest).is_ok());
    }

    #[test]
    fn f6_incomplete_source_blocks_verified() {
        let (_, manifest) =
            build_archive_with_completeness(events(), attestation(false));
        assert!(!manifest.verified);
        assert!(!manifest.completeness[0].complete);
    }

    #[test]
    fn f6_block_gap_blocks_verified() {
        // Blocks 7 and 9 with 8 missing, under an all-complete attestation.
        let gap_events = vec![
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
            MarketEvent::chain_block(
                "sqd_portal",
                "plume-mainnet",
                "PLUME",
                1_798_111_800,
                10_000,
                BlockData {
                    number: 9,
                    hash: "0xdef".to_string(),
                    parent_hash: None,
                    tx_count: 0,
                },
                1_798_111_002,
            ),
        ];
        let (_, manifest) =
            build_archive_with_completeness(gap_events, attestation(true));
        assert!(!manifest.verified);
    }

    /// Regression (F-6): a manifest whose `verified` flag was flipped on
    /// over an incomplete attestation (or a gapped archive) must fail
    /// verification — the claim is checked, not trusted.
    #[test]
    fn f6_verify_rejects_verified_claim_without_backing() {
        let (bytes, mut manifest) =
            build_archive_with_completeness(events(), attestation(false));
        manifest.verified = true;
        let err = verify_archive(&bytes, &manifest).unwrap_err();
        assert!(err.contains("claims verified"), "got: {err}");

        let (bytes2, mut manifest2) =
            build_archive_with_completeness(events(), attestation(true));
        manifest2.completeness.clear();
        let err2 = verify_archive(&bytes2, &manifest2).unwrap_err();
        assert!(err2.contains("claims verified"), "got: {err2}");
    }

    /// Pre-F-6 manifests (no `verified`/`completeness` fields on the
    /// wire) still deserialise, reading as unverified.
    #[test]
    fn f6_legacy_manifest_deserialises_unverified() {
        let legacy = r#"{"schema_version":1,"event_count":2,"sha256":"ab",
            "first_event_ts":null,"last_event_ts":null}"#;
        let manifest: Manifest = serde_json::from_str(legacy).unwrap();
        assert!(!manifest.verified);
        assert!(manifest.completeness.is_empty());
    }
}
