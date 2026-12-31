// components/ — shared components (the census library seed list's
// component tier: SceneState, skeletons, TransportBadge, badges, chips,
// CopyButton, CodeBlock/DiffBlock/RichBody, HoverCard, Sparkline…).
// Lands: W5–W6 with the tranches that first need each component.
// Layer rule: components/ may import lib/, services/, state/ — never
// features/ or app/ (ADR-2 §4).
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
