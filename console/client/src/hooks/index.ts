// hooks/ — the shared hooks that are not feature-owned (census: useNow,
// useLiveUpdates, useResolvedTheme, useTweenedNumber, useHeartbeatStale,
// useToolStatus, useSwarmStatus, useAutoOpenGroup). Lands: W5 (the
// wait/freshness/streaming machinery moves exactly once, as a unit —
// ADR-2 §7). Same layer rule as components/ (ADR-2 §4).
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
