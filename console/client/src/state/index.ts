// state/ — layered state (ADR-2): the navigation state (see
// navigation.ts), TimeModeContext, and the single preference store
// (state/prefs, W5) owning all three localStorage keys and the ViewPrefs
// fields with their exact key strings and load-bearing effect order.
// state/ may import lib/ and services/ — no components or features.
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
