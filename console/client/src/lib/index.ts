// lib/ — pure, framework-free code: format/* helpers, constants
// (POLL_INTERVAL_MS, WATCHDOG_INTERVAL_MS, FIELDS, VIEW_GROUPS,
// VIEW_ICON_PATHS, PALETTE_VIEWS), the census type blocks grouped by
// domain, motion, sound (ADR-2). Lands: W5. lib/ imports nothing from
// the application (ADR-2 §1) — enforced by the lint boundary rules.
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
