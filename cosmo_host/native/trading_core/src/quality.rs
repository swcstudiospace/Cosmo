//! Data-quality gates: pure functions over event streams.
//!
//! Three gates, mirroring the W0 charter's halt rules at the data layer:
//! - **Staleness** — a price tick older than its feed's freshness bound
//!   (the charter fixes the rule; per-feed bounds are the W1 defaults
//!   below, to be loaded from `risk_limits.json` by the W3 governor).
//! - **Block gaps** — missing block numbers in a chain's block sequence.
//! - **Cross-source disagreement** — same-instrument prices from
//!   different sources, close in time, differing beyond tolerance.
//! - **Chain linkage** — within a contiguous archived block range, each
//!   block's recorded parent hash must equal the previous block's hash.
//!
//! Gates flag and quarantine; they never mutate or drop events.

use std::collections::BTreeMap;

use crate::event::{EventKind, MarketEvent};

/// Per-feed freshness bounds in seconds (W1 defaults). Archive chain data
/// (SQD) is historical by construction and has no freshness bound.
pub fn freshness_bound_secs(source: &str) -> Option<i64> {
    match source {
        "pyth_hermes" => Some(120),
        "dia" => Some(900),
        "coinmarketcap" => Some(1_800),
        _ => None,
    }
}

/// Default cross-source price tolerance: 500 bps (5%). PLUME liquidity is
/// thin (build plan §11), so the W1 default is deliberately wide; the
/// disagreement itself is the signal, recorded as a flag either way when
/// it fires.
pub const DEFAULT_PRICE_TOLERANCE_BPS: u32 = 500;

/// Default window within which two ticks count as "the same moment" for
/// the disagreement gate: 300 seconds.
pub const DEFAULT_PRICE_WINDOW_SECS: i64 = 300;

/// What a gate found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FlagKind {
    Stale,
    BlockGap,
    PriceDisagreement,
    /// A block whose recorded parent hash does not match the previous
    /// block's hash (PR #246 finding F-14): the chain the archive claims
    /// to record is not the chain the blocks themselves link into.
    ChainLinkBreak,
}

/// One quarantined finding. `event_ids` names every event involved.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DqFlag {
    pub kind: FlagKind,
    pub event_ids: Vec<String>,
    pub detail: String,
}

/// Flag price ticks whose age at `now_ts` exceeds their feed's freshness
/// bound. Chain events and bound-less sources are never stale.
pub fn check_staleness(events: &[MarketEvent], now_ts: i64) -> Vec<DqFlag> {
    let mut flags = Vec::new();
    for ev in events {
        if ev.kind != EventKind::PriceTick {
            continue;
        }
        if let Some(bound) = freshness_bound_secs(&ev.source) {
            let age = now_ts - ev.event_ts;
            if age > bound {
                flags.push(DqFlag {
                    kind: FlagKind::Stale,
                    event_ids: vec![ev.event_id.clone()],
                    detail: format!(
                        "{} tick for {} is {age}s old at {now_ts}, bound is {bound}s",
                        ev.source, ev.instrument
                    ),
                });
            }
        }
    }
    flags
}

/// Flag gaps in each chain's block sequence. One flag per contiguous
/// missing range.
pub fn check_block_gaps(events: &[MarketEvent]) -> Vec<DqFlag> {
    let mut by_chain: BTreeMap<&str, Vec<&MarketEvent>> = BTreeMap::new();
    for ev in events.iter().filter(|e| e.kind == EventKind::ChainBlock) {
        by_chain.entry(ev.chain.as_str()).or_default().push(ev);
    }
    let mut flags = Vec::new();
    for (chain, mut blocks) in by_chain {
        blocks.sort_by_key(|b| b.block_number().unwrap_or(0));
        for pair in blocks.windows(2) {
            let (a, b) = (pair[0], pair[1]);
            let (na, nb) = (
                a.block_number().unwrap_or(0),
                b.block_number().unwrap_or(0),
            );
            if nb > na + 1 {
                flags.push(DqFlag {
                    kind: FlagKind::BlockGap,
                    event_ids: vec![a.event_id.clone(), b.event_id.clone()],
                    detail: format!(
                        "{chain}: blocks {}..{} missing between {} and {}",
                        na + 1,
                        nb - 1,
                        na,
                        nb
                    ),
                });
            }
        }
    }
    flags
}

/// Flag same-instrument price ticks from **different** sources whose
/// timestamps fall within `window_secs` of each other and whose prices
/// differ by more than `tolerance_bps` (relative to the lower price).
pub fn check_price_disagreement(
    events: &[MarketEvent],
    tolerance_bps: u32,
    window_secs: i64,
) -> Vec<DqFlag> {
    let mut by_instrument: BTreeMap<&str, Vec<&MarketEvent>> = BTreeMap::new();
    for ev in events.iter().filter(|e| e.kind == EventKind::PriceTick) {
        by_instrument.entry(ev.instrument.as_str()).or_default().push(ev);
    }
    let mut flags = Vec::new();
    for (instrument, ticks) in by_instrument {
        for (i, a) in ticks.iter().enumerate() {
            for b in ticks.iter().skip(i + 1) {
                if a.source == b.source {
                    continue;
                }
                if (a.event_ts - b.event_ts).abs() > window_secs {
                    continue;
                }
                let (pa, pb) = match (a.price_f64(), b.price_f64()) {
                    (Some(x), Some(y)) if x > 0.0 && y > 0.0 => (x, y),
                    _ => continue,
                };
                let lo = pa.min(pb);
                let hi = pa.max(pb);
                let spread_bps = ((hi - lo) / lo * 10_000.0).round() as u32;
                if spread_bps > tolerance_bps {
                    flags.push(DqFlag {
                        kind: FlagKind::PriceDisagreement,
                        event_ids: vec![a.event_id.clone(), b.event_id.clone()],
                        detail: format!(
                            "{instrument}: {}={} vs {}={} disagree by {spread_bps}bps, tolerance {tolerance_bps}bps",
                            a.source,
                            a.price.as_ref().map(|p| p.price.as_str()).unwrap_or("?"),
                            b.source,
                            b.price.as_ref().map(|p| p.price.as_str()).unwrap_or("?"),
                        ),
                    });
                }
            }
        }
    }
    flags
}

/// Flag broken SQD parent linkage (PR #246 finding F-14): within each
/// chain, for every pair of blocks whose numbers are contiguous
/// (`next == prev + 1`, i.e. inside a contiguous archived range), the
/// next block's `parent_hash` must equal the previous block's `hash`.
/// A block that records no parent hash cannot be checked and is not
/// flagged — absence of evidence is recorded by the completeness
/// attestation, not invented here. Non-contiguous pairs are the block
/// gap gate's concern, not this one's.
pub fn check_chain_linkage(events: &[MarketEvent]) -> Vec<DqFlag> {
    let mut by_chain: BTreeMap<&str, Vec<&MarketEvent>> = BTreeMap::new();
    for ev in events.iter().filter(|e| e.kind == EventKind::ChainBlock) {
        by_chain.entry(ev.chain.as_str()).or_default().push(ev);
    }
    let mut flags = Vec::new();
    for (chain, mut blocks) in by_chain {
        blocks.sort_by_key(|b| b.block_number().unwrap_or(0));
        for pair in blocks.windows(2) {
            let (a, b) = (pair[0], pair[1]);
            let (na, nb) = (
                a.block_number().unwrap_or(0),
                b.block_number().unwrap_or(0),
            );
            if nb != na + 1 {
                continue;
            }
            let (Some(a_block), Some(b_block)) = (&a.block, &b.block) else {
                continue;
            };
            if let Some(parent) = &b_block.parent_hash {
                if *parent != a_block.hash {
                    flags.push(DqFlag {
                        kind: FlagKind::ChainLinkBreak,
                        event_ids: vec![a.event_id.clone(), b.event_id.clone()],
                        detail: format!(
                            "{chain}: block {nb} parentHash {parent} != block {na} hash {}",
                            a_block.hash
                        ),
                    });
                }
            }
        }
    }
    flags
}

/// Run every gate and return all flags.
pub fn check_all(events: &[MarketEvent], now_ts: i64) -> Vec<DqFlag> {
    let mut flags = check_staleness(events, now_ts);
    flags.extend(check_block_gaps(events));
    flags.extend(check_price_disagreement(
        events,
        DEFAULT_PRICE_TOLERANCE_BPS,
        DEFAULT_PRICE_WINDOW_SECS,
    ));
    flags.extend(check_chain_linkage(events));
    flags
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::{BlockData, PriceData};

    const NOW: i64 = 1_798_111_800;

    fn block(number: u64, ts: i64) -> MarketEvent {
        MarketEvent::chain_block(
            "sqd_portal",
            "plume-mainnet",
            "PLUME",
            NOW,
            10_000,
            BlockData {
                number,
                hash: format!("0x{number:064x}"),
                parent_hash: None,
                tx_count: 0,
            },
            ts,
        )
    }

    fn tick(source: &str, instrument: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            source,
            "reference",
            instrument,
            NOW,
            8_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: None,
            },
            ts,
        )
    }

    // --- The corrupted-feed demonstration (W1 receipt names these tests).
    // One stream carrying all three corruptions at once.

    fn corrupted_stream() -> Vec<MarketEvent> {
        vec![
            block(100, NOW - 10),
            block(101, NOW - 9),
            // gap: 102, 103 missing
            block(104, NOW - 8),
            // stale: a DIA tick an hour old (bound 900s)
            tick("dia", "PLUME", "0.0088", NOW - 3_600),
            // disagreement: two fresh PLUME prices 25% apart
            tick("coinmarketcap", "PLUME", "0.0088", NOW - 5),
            tick("pyth_hermes", "PLUME", "0.0110", NOW - 4),
        ]
    }

    #[test]
    fn dq_flags_stale_event() {
        let flags = check_staleness(&corrupted_stream(), NOW);
        assert_eq!(flags.len(), 1);
        assert_eq!(flags[0].kind, FlagKind::Stale);
        assert!(flags[0].event_ids[0].starts_with("dia:reference:PLUME:price:"));
    }

    #[test]
    fn dq_flags_block_gap() {
        let flags = check_block_gaps(&corrupted_stream());
        assert_eq!(flags.len(), 1);
        assert_eq!(flags[0].kind, FlagKind::BlockGap);
        assert!(flags[0].detail.contains("102..103"), "got: {}", flags[0].detail);
    }

    #[test]
    fn dq_flags_price_disagreement() {
        let flags = check_price_disagreement(
            &corrupted_stream(),
            DEFAULT_PRICE_TOLERANCE_BPS,
            DEFAULT_PRICE_WINDOW_SECS,
        );
        assert_eq!(flags.len(), 1);
        assert_eq!(flags[0].kind, FlagKind::PriceDisagreement);
        assert_eq!(flags[0].event_ids.len(), 2);
    }

    #[test]
    fn dq_clean_stream_passes() {
        let clean = vec![
            block(100, NOW - 10),
            block(101, NOW - 9),
            block(102, NOW - 8),
            tick("dia", "PLUME", "0.0088", NOW - 60),
            tick("coinmarketcap", "PLUME", "0.00881", NOW - 55),
        ];
        assert!(check_all(&clean, NOW).is_empty());
    }

    fn linked_block(number: u64, hash: &str, parent: Option<&str>, ts: i64) -> MarketEvent {
        MarketEvent::chain_block(
            "sqd_portal",
            "plume-mainnet",
            "PLUME",
            NOW,
            10_000,
            BlockData {
                number,
                hash: hash.to_string(),
                parent_hash: parent.map(str::to_string),
                tx_count: 0,
            },
            ts,
        )
    }

    /// Regression (F-14): SQD parent linkage is validated — a block
    /// whose parentHash does not equal the previous block's hash is
    /// flagged; a correctly linked contiguous range is not.
    #[test]
    fn f14_chain_linkage_flags_broken_parent() {
        let broken = vec![
            linked_block(100, "0xaaa", None, NOW - 10),
            linked_block(101, "0xbbb", Some("0xWRONG"), NOW - 9),
            linked_block(102, "0xccc", Some("0xbbb"), NOW - 8),
        ];
        let flags = check_chain_linkage(&broken);
        assert_eq!(flags.len(), 1);
        assert_eq!(flags[0].kind, FlagKind::ChainLinkBreak);
        assert!(flags[0].detail.contains("101"), "got: {}", flags[0].detail);

        let sound = vec![
            linked_block(100, "0xaaa", None, NOW - 10),
            linked_block(101, "0xbbb", Some("0xaaa"), NOW - 9),
            linked_block(102, "0xccc", Some("0xbbb"), NOW - 8),
        ];
        assert!(check_chain_linkage(&sound).is_empty());
        // A gap pair is not a linkage question (the gap gate owns it),
        // and a missing parentHash is uncheckable, not a break.
        let gapped = vec![
            linked_block(100, "0xaaa", None, NOW - 10),
            linked_block(105, "0xfff", Some("0xWRONG"), NOW - 9),
            linked_block(106, "0xggg", None, NOW - 8),
        ];
        assert!(check_chain_linkage(&gapped).is_empty());
    }

    #[test]
    fn dq_same_source_spread_is_not_disagreement() {
        let stream = vec![
            tick("dia", "PLUME", "0.0088", NOW - 5),
            tick("dia", "PLUME", "0.0110", NOW - 4),
        ];
        assert!(check_price_disagreement(
            &stream,
            DEFAULT_PRICE_TOLERANCE_BPS,
            DEFAULT_PRICE_WINDOW_SECS
        )
        .is_empty());
    }
}
