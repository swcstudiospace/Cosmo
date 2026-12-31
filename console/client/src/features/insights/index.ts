// features/insights — SearchView, RiverView, PredictedBlocksView, AnomaliesView, DependenciesView, PatternsView, DecisionsView, VerifyView, GlanceView.
// Lands: W6 leaf tranches.
// Layer rule (ADR-2 §5): a feature may import lib/, services/, state/,
// components/, hooks/ and its own internals; another feature only through
// that feature's index.ts, with the edge recorded in the seam map.
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
