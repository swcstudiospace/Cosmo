//! Archive + replay.
//!
//! An archive is a JSONL file of canonical event lines plus a manifest
//! (event count + SHA-256 of the canonical bytes). Replay re-reads the
//! recorded source envelopes, re-parses them through the adapters, and
//! rebuilds the archive; because ingest timestamps travel with the
//! envelope and serialisation is deterministic, a rebuild reproduces the
//! original bytes — and therefore the original hash — exactly.
//!
//! **Trust boundary** (PR #246 finding F-13): verification proves the
//! *internal consistency* of an archive — that the manifest's counts,
//! hash, completeness attestation and data-quality summary all agree
//! with the archive's actual payloads. It does **not** prove the
//! authenticity of the payloads' origin: nothing here is signed. Origin
//! trust is what per-source provenance (every event carries its source
//! and both timestamps) and the data-quality gates are for; a future
//! signing wave can add origin authenticity on top of this layer.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::event::{EventKind, MarketEvent};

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
    /// Events this source contributed to the archive (PR #246 finding
    /// F-7). Stamped by the archive builder from the actual event set —
    /// never taken from the caller's word — and cross-checked by
    /// [`verify_archive`] against the archive's per-source counts, so a
    /// doctored attestation disagrees with the payloads it describes.
    #[serde(default)]
    pub events: usize,
}

/// Data-quality outcome recorded in the manifest (PR #246 finding
/// F-14): counts of gate flags over the archive's event set, computed
/// by [`summarise_dq`] at build time and recomputed by
/// [`verify_archive`]. The behaviour chosen for F-14: flagged events
/// stay in the archive (gates flag, they do not drop), but a `verified`
/// verdict requires **zero flags of every kind** — no block gaps, no
/// chain-link breaks, and no stale or cross-source-disagreeing price
/// ticks among the included events.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DqSummary {
    pub stale: usize,
    pub block_gap: usize,
    pub price_disagreement: usize,
    pub chain_link_break: usize,
    /// Duplicated block numbers (PR #246 finding F-19). Defaults to 0
    /// when deserialising a pre-F-19 manifest; verification recomputes
    /// the true count, so the default cannot launder a duplicate.
    #[serde(default)]
    pub duplicate_block: usize,
}

impl DqSummary {
    /// True when every gate passed over the event set.
    pub fn is_clean(&self) -> bool {
        self.stale == 0
            && self.block_gap == 0
            && self.price_disagreement == 0
            && self.chain_link_break == 0
            && self.duplicate_block == 0
    }

    /// Total flags across all gates.
    pub fn total(&self) -> usize {
        self.stale
            + self.block_gap
            + self.price_disagreement
            + self.chain_link_break
            + self.duplicate_block
    }
}

/// Run the data-quality gates over an event set and summarise the flag
/// counts. Staleness is judged at the archive's own latest ingest
/// timestamp (the maximum `ingest_ts` present), so the summary is a
/// pure function of the archive bytes and verification recomputes
/// exactly what the builder computed.
pub fn summarise_dq(events: &[MarketEvent]) -> DqSummary {
    let now_ts = events.iter().map(|e| e.ingest_ts).max().unwrap_or(0);
    let mut summary = DqSummary::default();
    for flag in crate::quality::check_all(events, now_ts) {
        match flag.kind {
            crate::quality::FlagKind::Stale => summary.stale += 1,
            crate::quality::FlagKind::BlockGap => summary.block_gap += 1,
            crate::quality::FlagKind::PriceDisagreement => summary.price_disagreement += 1,
            crate::quality::FlagKind::ChainLinkBreak => summary.chain_link_break += 1,
            crate::quality::FlagKind::DuplicateBlock => summary.duplicate_block += 1,
        }
    }
    summary
}

/// How many "received units" an archive holds for one source — the
/// unit the completeness attestation's `received` field counts. For
/// SQD the fetch unit is blocks (one payload yields blocks plus their
/// txs/logs); for the price sources the unit is the tick itself. This
/// is the archive-side yardstick [`verify_archive`] cross-checks the
/// attestation against (F-7).
fn received_units(events: &[MarketEvent], source: &str) -> usize {
    if source == "sqd_portal" {
        // One counting rule everywhere (PR #246 finding F-19): SQD
        // received units are *distinct* block numbers. Before the fix
        // this counted chain_block events including duplicates, while
        // `build_sample` counted deduplicated block numbers — a
        // repeated block line made the attestation and the archive
        // disagree. The duplication itself is not hidden by the
        // dedup: it surfaces as a `duplicate_block` DQ flag.
        events
            .iter()
            .filter(|e| e.source == source && e.kind == EventKind::ChainBlock)
            .filter_map(|e| e.block_number().map(|n| (e.chain.clone(), n)))
            .collect::<std::collections::BTreeSet<_>>()
            .len()
    } else {
        events.iter().filter(|e| e.source == source).count()
    }
}

/// Cross-check a completeness attestation against the archive's actual
/// contents (PR #246 finding F-7). Every entry must agree with the
/// payloads it describes: its stamped event count equals the archive's
/// per-source event count, its `received` equals the archive's
/// received units for that source, and a `complete` entry must have
/// `received == expected` wherever an expected count exists. Any
/// inconsistency is an error — flipping `verified`/`complete` flags on
/// a manifest cannot survive this check when the underlying fetch
/// shortfall is recorded in the counts.
fn attestation_consistent(
    events: &[MarketEvent],
    completeness: &[SourceCompleteness],
) -> Result<(), String> {
    for entry in completeness {
        let actual_events = events.iter().filter(|e| e.source == entry.source).count();
        if entry.events != actual_events {
            return Err(format!(
                "completeness attestation inconsistent with archive: source {} \
                 claims {} events, archive holds {actual_events}",
                entry.source, entry.events
            ));
        }
        let units = received_units(events, &entry.source);
        if entry.received != units {
            return Err(format!(
                "completeness attestation inconsistent with archive: source {} \
                 claims received {}, archive holds {units}",
                entry.source, entry.received
            ));
        }
        if entry.complete {
            if let Some(expected) = entry.expected {
                if expected != entry.received {
                    return Err(format!(
                        "completeness attestation inconsistent: source {} is marked \
                         complete but expected {expected} != received {}",
                        entry.source, entry.received
                    ));
                }
            }
        }
    }
    Ok(())
}

/// True when every source present in the event set has a completeness
/// entry — a `verified` verdict may not silently omit a source.
fn attestation_covers(events: &[MarketEvent], completeness: &[SourceCompleteness]) -> bool {
    events
        .iter()
        .map(|e| e.source.as_str())
        .collect::<std::collections::BTreeSet<_>>()
        .iter()
        .all(|src| completeness.iter().any(|c| c.source == *src))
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
    /// Data-quality summary over the archive's events (F-14), computed
    /// at build time; verification recomputes and compares it. Defaults
    /// to all-zero when deserialising a pre-F-14 manifest — and since
    /// verification recomputes the true counts, a legacy manifest over
    /// a flagged archive now fails verification rather than passing
    /// silently, which is the safe direction.
    #[serde(default)]
    pub dq: DqSummary,
}

/// Canonical event order: by event timestamp, then source, instrument
/// and event id, with the event's full canonical JSON as the final
/// tie-breaker — a total order, so any input permutation of the same
/// event set yields the same archive.
///
/// The JSON tie-breaker is load-bearing (PR #246 finding F-1): since
/// round 2 the `price_tick` event id incorporates chain and canonical
/// price, so distinct ticks no longer collide on the named keys — but
/// two events can still tie on every named key (e.g. ticks differing
/// only in volume), and without a final total tie-breaker their
/// relative order (and thus the archive bytes and hash) would depend
/// on the input permutation.
/// Canonical indices plus each event's canonical JSON, serialised
/// once per event (F-8). Comparing precomputed JSON strings avoids
/// re-serialising both operands on every sort comparison — with
/// near-duplicate events sharing every named key, that cost is
/// O(n log n) serialisations in the naive comparator.
pub(crate) fn canonical_indices_and_json(events: &[MarketEvent]) -> (Vec<usize>, Vec<String>) {
    let canonical_json: Vec<String> = events.iter().map(|e| e.to_canonical_json()).collect();
    let mut indices: Vec<usize> = (0..events.len()).collect();
    indices.sort_by(|&a, &b| {
        let (ea, eb) = (&events[a], &events[b]);
        ea.event_ts
            .cmp(&eb.event_ts)
            .then_with(|| ea.source.cmp(&eb.source))
            .then_with(|| ea.instrument.cmp(&eb.instrument))
            .then_with(|| ea.event_id.cmp(&eb.event_id))
            .then_with(|| canonical_json[a].cmp(&canonical_json[b]))
    });
    (indices, canonical_json)
}

pub fn canonical_order(events: &mut [MarketEvent]) {
    // Cached key: the canonical JSON tie-breaker is built once per
    // event, not per comparison (F-8).
    events.sort_by_cached_key(|e| {
        (
            e.event_ts,
            e.source.clone(),
            e.instrument.clone(),
            e.event_id.clone(),
            e.to_canonical_json(),
        )
    });
}

/// SHA-256 of the canonical archive bytes, hashed incrementally per
/// event — never materialises the whole serialisation (F-6).
pub fn archive_sha256(ordered_events: &[MarketEvent]) -> String {
    let mut hasher = Sha256::new();
    for ev in ordered_events {
        hasher.update(ev.to_canonical_json().as_bytes());
        hasher.update(b"\n");
    }
    format!("{:x}", hasher.finalize())
}

/// Total canonical-archive length if it is at most `cap`; `None` as
/// soon as it exceeds `cap`. Sums per-event lengths without building
/// the full serialisation, so the check itself stays bounded (F-6).
pub fn canonical_archive_len_capped(events: &[MarketEvent], cap: usize) -> Option<usize> {
    let mut total: usize = 0;
    for ev in events {
        total = total
            .checked_add(ev.to_canonical_json().len())?
            .checked_add(1)?;
        if total > cap {
            return None;
        }
    }
    Some(total)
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
/// The manifest is `verified` only when **all** of these hold:
/// - the attestation is non-empty and every source in it is complete;
/// - the attestation is consistent with the event set it describes
///   (received/expected/event counts agree — F-7);
/// - the attestation covers every source present in the events;
/// - the data-quality summary is clean: no block gaps, no chain-link
///   breaks, no stale or cross-source-disagreeing price ticks (F-14).
///
/// Each entry's `events` count is stamped here from the actual event
/// set, overwriting whatever the caller supplied — the attestation
/// describes the archive, and the archive is the authority.
pub fn build_archive_with_completeness(
    mut events: Vec<MarketEvent>,
    mut completeness: Vec<SourceCompleteness>,
) -> (String, Manifest) {
    canonical_order(&mut events);
    let bytes = archive_bytes(&events);
    for entry in &mut completeness {
        entry.events = events.iter().filter(|e| e.source == entry.source).count();
    }
    let dq = summarise_dq(&events);
    let verified = !completeness.is_empty()
        && completeness.iter().all(|c| c.complete)
        && attestation_consistent(&events, &completeness).is_ok()
        && attestation_covers(&events, &completeness)
        && dq.is_clean();
    let manifest = Manifest {
        schema_version: crate::event::SCHEMA_VERSION,
        event_count: events.len(),
        sha256: sha256_hex(&bytes),
        first_event_ts: events.first().map(|e| e.event_ts),
        last_event_ts: events.last().map(|e| e.event_ts),
        verified,
        completeness,
        dq,
    };
    (bytes, manifest)
}

/// Read an archive back into events (the replay read path).
pub fn read_archive(bytes: &str) -> Result<Vec<MarketEvent>, String> {
    read_archive_bounded_inner(bytes, None)
}

/// Read an archive back into events, refusing as soon as the event
/// count exceeds `max_events` — during parsing, so a file of many
/// tiny lines never allocates the full event set before refusal.
pub fn read_archive_bounded(bytes: &str, max_events: usize) -> Result<Vec<MarketEvent>, String> {
    read_archive_bounded_inner(bytes, Some(max_events))
}

fn read_archive_bounded_inner(
    bytes: &str,
    max_events: Option<usize>,
) -> Result<Vec<MarketEvent>, String> {
    let mut events = Vec::new();
    for (lineno, line) in bytes.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let ev: MarketEvent =
            serde_json::from_str(line).map_err(|e| format!("archive line {}: {e}", lineno + 1))?;
        events.push(ev);
        if let Some(max) = max_events {
            if events.len() > max {
                return Err(format!(
                    "archive holds over {max} events (ingestion bound exceeded at line {})",
                    lineno + 1
                ));
            }
        }
    }
    Ok(events)
}

/// Verify an archive against its manifest. The checks, in order:
/// event count and SHA-256 of the canonical bytes; the manifest's DQ
/// summary against a recomputation over the archive's events (F-14);
/// the completeness attestation against the archive's actual
/// per-source counts (F-7 — applied whenever an attestation is
/// present, claimed-verified or not); and, for a manifest claiming
/// `verified`, the full verdict rules (F-6/F-7/F-14): a non-empty,
/// all-complete, archive-consistent attestation covering every source
/// in the archive, over a DQ-clean event set. The Elixir mirror
/// (`CosmoHost.Trading.Manifest.verify/2`) applies the same rules.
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
    let events = read_archive(bytes)?;
    // W7 (PR #246 F-27): the manifest's own descriptive fields
    // must describe THIS archive — schema version, first/last
    // event timestamps, and the canonical line order were
    // previously taken on trust (only count/hash/DQ were
    // recomputed), so a doctored schema_version or first/last
    // window passed verification untouched.
    if manifest.schema_version != crate::event::SCHEMA_VERSION {
        return Err(format!(
            "schema_version mismatch: manifest {}, supported {}",
            manifest.schema_version,
            crate::event::SCHEMA_VERSION
        ));
    }
    // PR #275 F-3: the window is derived the builder's way —
    // build_archive stamps first/last from the canonically
    // ordered sequence (canonical_order sorts by event_ts first,
    // so these equal the min/max, but the derivation is the
    // builder's, not a parallel one).
    let mut reordered = events.clone();
    canonical_order(&mut reordered);
    let first_ts = reordered.first().map(|e| e.event_ts);
    let last_ts = reordered.last().map(|e| e.event_ts);
    if manifest.first_event_ts != first_ts || manifest.last_event_ts != last_ts {
        return Err(format!(
            "event window mismatch: manifest {:?}..{:?}, archive {:?}..{:?}",
            manifest.first_event_ts, manifest.last_event_ts, first_ts, last_ts
        ));
    }
    // PR #275 F-2: the canonical-order check compares the PARSED
    // event sequence against its canonical sort — order is a
    // property of the events, not of the byte framing. The
    // earlier byte-equality form also rejected archives whose
    // lines were semantically canonical but framed differently
    // (missing trailing newline, CRLF endings, non-canonical
    // per-line spacing), even with a matching manifest hash; the
    // hash above already pins the bytes themselves.
    if reordered != events {
        return Err("archive lines are not in canonical order".to_string());
    }
    // F-14: the recorded DQ outcome must be the outcome the archive's
    // events actually produce — a doctored summary is a mismatch.
    let dq = summarise_dq(&events);
    if dq != manifest.dq {
        return Err(format!(
            "dq summary mismatch: manifest {:?}, archive recomputed {:?}",
            manifest.dq, dq
        ));
    }
    // F-7: an attestation, when present, must describe *this* archive.
    if !manifest.completeness.is_empty() {
        attestation_consistent(&events, &manifest.completeness)?;
    }
    // F-6/F-7/F-14: a manifest claiming `verified` must back the claim.
    // (A manifest that does not claim verified needs no such backing;
    // the claim is what is being policed.)
    if manifest.verified {
        if manifest.completeness.is_empty() || manifest.completeness.iter().any(|c| !c.complete) {
            return Err(
                "manifest claims verified but its completeness attestation is \
                 missing or incomplete"
                    .to_string(),
            );
        }
        if !attestation_covers(&events, &manifest.completeness) {
            return Err(
                "manifest claims verified but its completeness attestation does \
                 not cover every source in the archive"
                    .to_string(),
            );
        }
        if !dq.is_clean() {
            return Err(format!(
                "manifest claims verified but the archive fails data-quality \
                 gates: {dq:?}"
            ));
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
    /// instrument) but differing in chain/price must order identically
    /// under any input permutation. In round 1 their event ids collided
    /// (the id was derived from exactly the shared fields) and only the
    /// canonical-JSON tie-breaker kept the order total; since round 2
    /// the ids themselves differ (see the `f1r_` test in event.rs), and
    /// the tie-breaker remains for any residual named-key ties.
    #[test]
    fn f1_canonical_order_total_for_ticks_sharing_event_id() {
        let a = tick("ethereum", "0.0090");
        let b = tick("plume-mainnet", "0.0088");
        assert_ne!(a.event_id, b.event_id);
        assert_eq!(a.event_ts, b.event_ts);
        let (bytes_ab, manifest_ab) = build_archive(vec![a.clone(), b.clone()]);
        let (bytes_ba, manifest_ba) = build_archive(vec![b, a]);
        assert_eq!(bytes_ab, bytes_ba);
        assert_eq!(manifest_ab.sha256, manifest_ba.sha256);
        // The order is the canonical-JSON order, pinned explicitly.
        let lines: Vec<&str> = bytes_ab.lines().collect();
        assert!(
            lines[0].contains("\"chain\":\"ethereum\""),
            "got: {}",
            lines[0]
        );
        assert!(lines[1].contains("\"chain\":\"plume-mainnet\""));
    }

    fn attestation(complete: bool) -> Vec<SourceCompleteness> {
        // Covers both sources present in `events()`: one DIA tick and
        // one SQD block (the SQD received unit is the block).
        vec![
            SourceCompleteness {
                source: "dia".to_string(),
                expected: Some(1),
                received: 1,
                complete,
                detail: "http 200".to_string(),
                events: 0,
            },
            SourceCompleteness {
                source: "sqd_portal".to_string(),
                expected: Some(1),
                received: 1,
                complete,
                detail: "1 block".to_string(),
                events: 0,
            },
        ]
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
        let (bytes, manifest) = build_archive_with_completeness(events(), attestation(true));
        assert!(manifest.verified);
        assert!(verify_archive(&bytes, &manifest).is_ok());
    }

    #[test]
    fn f6_incomplete_source_blocks_verified() {
        let (_, manifest) = build_archive_with_completeness(events(), attestation(false));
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
        let (_, manifest) = build_archive_with_completeness(gap_events, attestation(true));
        assert!(!manifest.verified);
    }

    /// Regression (F-6): a manifest whose `verified` flag was flipped on
    /// over an incomplete attestation (or a gapped archive) must fail
    /// verification — the claim is checked, not trusted.
    #[test]
    fn f6_verify_rejects_verified_claim_without_backing() {
        let (bytes, mut manifest) = build_archive_with_completeness(events(), attestation(false));
        manifest.verified = true;
        let err = verify_archive(&bytes, &manifest).unwrap_err();
        assert!(err.contains("claims verified"), "got: {err}");

        let (bytes2, mut manifest2) = build_archive_with_completeness(events(), attestation(true));
        manifest2.completeness.clear();
        let err2 = verify_archive(&bytes2, &manifest2).unwrap_err();
        assert!(err2.contains("claims verified"), "got: {err2}");
    }

    /// Regression (F-7): flipping `verified` and a source's `complete`
    /// flag to true must be detected when the underlying shortfall is
    /// in the counts. Before the fix verify trusted the flags: a Pyth
    /// entry with expected 4 / received 0 could be flipped to
    /// complete+verified and passed.
    #[test]
    fn f7_verify_rejects_flipped_complete_over_shortfall() {
        let mut att = attestation(true);
        att.push(SourceCompleteness {
            source: "pyth_hermes".to_string(),
            expected: Some(4),
            received: 0,
            complete: false,
            detail: "http 401".to_string(),
            events: 0,
        });
        let (bytes, mut manifest) = build_archive_with_completeness(events(), att);
        assert!(!manifest.verified);
        // The flip: claim everything complete and the archive verified.
        manifest.verified = true;
        for c in &mut manifest.completeness {
            c.complete = true;
        }
        let err = verify_archive(&bytes, &manifest).unwrap_err();
        assert!(err.contains("pyth_hermes"), "got: {err}");
    }

    /// Regression (F-7): the attestation's counts are cross-checked
    /// against the archive's actual per-source counts even when the
    /// manifest does not claim `verified` — a doctored `received` or
    /// `events` count is a verification error, not a free edit.
    #[test]
    fn f7_verify_rejects_doctored_counts() {
        let (bytes, manifest) = build_archive_with_completeness(events(), attestation(true));
        assert!(manifest.verified);
        assert!(verify_archive(&bytes, &manifest).is_ok());

        let mut doctored = manifest.clone();
        doctored.completeness[0].received = 5;
        let err = verify_archive(&bytes, &doctored).unwrap_err();
        assert!(err.contains("dia"), "got: {err}");

        let mut doctored = manifest.clone();
        doctored.completeness[0].events = 99;
        let err = verify_archive(&bytes, &doctored).unwrap_err();
        assert!(err.contains("dia"), "got: {err}");

        // Dropping a source's entry breaks coverage for a verified claim.
        let mut doctored = manifest;
        doctored.completeness.retain(|c| c.source != "sqd_portal");
        let err = verify_archive(&bytes, &doctored).unwrap_err();
        assert!(err.contains("cover"), "got: {err}");
    }

    /// Regression (F-14): the DQ outcome is recorded in the manifest
    /// and a `verified` verdict requires it clean — a stale tick under
    /// an all-complete attestation is not verified, and flipping the
    /// flag afterwards fails verification.
    #[test]
    fn f14_verified_requires_clean_dq() {
        let stale = vec![MarketEvent::price_tick(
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
            // 111_800s before ingest: far past DIA's 900s bound.
            1_798_000_000,
        )];
        let att = vec![SourceCompleteness {
            source: "dia".to_string(),
            expected: Some(1),
            received: 1,
            complete: true,
            detail: "http 200".to_string(),
            events: 0,
        }];
        let (bytes, mut manifest) = build_archive_with_completeness(stale, att);
        assert_eq!(manifest.dq.stale, 1);
        assert!(!manifest.verified);
        assert!(verify_archive(&bytes, &manifest).is_ok());
        manifest.verified = true;
        let err = verify_archive(&bytes, &manifest).unwrap_err();
        assert!(err.contains("data-quality"), "got: {err}");
        // A doctored DQ summary is itself a mismatch.
        let mut doctored = manifest.clone();
        doctored.verified = false;
        doctored.dq.stale = 0;
        let err = verify_archive(&bytes, &doctored).unwrap_err();
        assert!(err.contains("dq summary mismatch"), "got: {err}");
    }

    /// Regression (F-14): a chain-link break (block whose parentHash
    /// does not match the previous block's hash) is recorded in the DQ
    /// summary and blocks a verified verdict.
    #[test]
    fn f14_chain_link_break_blocks_verified() {
        let blocks = vec![
            MarketEvent::chain_block(
                "sqd_portal",
                "plume-mainnet",
                "PLUME",
                1_798_111_800,
                10_000,
                BlockData {
                    number: 7,
                    hash: "0xaaa".to_string(),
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
                    number: 8,
                    hash: "0xbbb".to_string(),
                    parent_hash: Some("0xWRONG".to_string()),
                    tx_count: 0,
                },
                1_798_111_001,
            ),
        ];
        let att = vec![SourceCompleteness {
            source: "sqd_portal".to_string(),
            expected: Some(2),
            received: 2,
            complete: true,
            detail: "2 blocks".to_string(),
            events: 0,
        }];
        let (_, manifest) = build_archive_with_completeness(blocks, att);
        assert_eq!(manifest.dq.chain_link_break, 1);
        assert!(!manifest.verified);
    }

    /// Regression (F-19): received units are counted deduplicated by
    /// block number in the archive exactly as in `build_sample` — a
    /// repeated block line does not inflate `received` — and the
    /// duplication surfaces in the DQ summary, blocking `verified`.
    /// Before the fix the archive counted the duplicate (received 3
    /// for 2 distinct blocks) while build_sample counted 2.
    #[test]
    fn f19_received_units_dedupe_duplicate_blocks() {
        let block = |number: u64, hash: &str, parent: Option<&str>, ts: i64| {
            MarketEvent::chain_block(
                "sqd_portal",
                "plume-mainnet",
                "PLUME",
                1_798_111_800,
                10_000,
                BlockData {
                    number,
                    hash: hash.to_string(),
                    parent_hash: parent.map(str::to_string),
                    tx_count: 0,
                },
                ts,
            )
        };
        // Block 8 recorded twice (identical line, as a repeated
        // payload line would produce).
        let evs = vec![
            block(7, "0xaaa", None, 1_798_111_000),
            block(8, "0xbbb", Some("0xaaa"), 1_798_111_001),
            block(8, "0xbbb", Some("0xaaa"), 1_798_111_001),
        ];
        assert_eq!(received_units(&evs, "sqd_portal"), 2);
        let att = vec![SourceCompleteness {
            source: "sqd_portal".to_string(),
            expected: Some(2),
            received: 2,
            complete: true,
            detail: "2 distinct blocks, one recorded twice".to_string(),
            events: 0,
        }];
        let (bytes, manifest) = build_archive_with_completeness(evs, att);
        assert_eq!(manifest.dq.duplicate_block, 1);
        assert!(
            !manifest.verified,
            "a duplicate blocks the verified verdict"
        );
        // The attestation (received = deduplicated count) is
        // consistent with the archive, so plain verification passes.
        assert!(verify_archive(&bytes, &manifest).is_ok());
    }

    #[test]
    fn f6_streaming_hash_and_capped_len_match_full_archive() {
        let mut evs = events();
        canonical_order(&mut evs);
        assert_eq!(archive_sha256(&evs), sha256_hex(&archive_bytes(&evs)));
        let full = archive_bytes(&evs).len();
        assert_eq!(canonical_archive_len_capped(&evs, full), Some(full));
        assert_eq!(canonical_archive_len_capped(&evs, full - 1), None);
    }

    #[test]
    fn bounded_read_refuses_over_limit_during_parsing() {
        let (bytes, _) = build_archive(events());
        assert_eq!(read_archive_bounded(&bytes, 2).unwrap().len(), 2);
        let err = read_archive_bounded(&bytes, 1).unwrap_err();
        assert!(err.contains("ingestion bound"), "got: {err}");
    }

    /// W7 (PR #246 F-27): the manifest's schema version, event
    /// window and line order are verified, not trusted.
    #[test]
    fn w7_verify_rejects_doctored_manifest_fields() {
        let (bytes, manifest) = build_archive(events());
        assert!(verify_archive(&bytes, &manifest).is_ok());

        let mut bad_schema = manifest.clone();
        bad_schema.schema_version = manifest.schema_version + 1;
        let err = verify_archive(&bytes, &bad_schema).unwrap_err();
        assert!(err.contains("schema_version"), "got: {err}");

        let mut bad_window = manifest.clone();
        bad_window.first_event_ts = Some(0);
        let err = verify_archive(&bytes, &bad_window).unwrap_err();
        assert!(err.contains("event window"), "got: {err}");

        // Same events, lines swapped out of canonical order: the
        // hash in the manifest no longer matches either, so doctor
        // the manifest hash to the swapped bytes — verification
        // must still refuse on canonical order alone.
        let mut lines: Vec<&str> = bytes.lines().collect();
        lines.swap(0, 1);
        let mut swapped = lines.join("\n");
        swapped.push('\n');
        let mut swapped_manifest = manifest.clone();
        swapped_manifest.sha256 = sha256_hex(&swapped);
        let err = verify_archive(&swapped, &swapped_manifest).unwrap_err();
        assert!(err.contains("canonical order"), "got: {err}");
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
