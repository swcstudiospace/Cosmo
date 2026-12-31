// features/surfaces — IdeView, TerminalView + TerminalPanel, BrowserView, MemoryView, RouterView, UpliftView, CommandsView + SlashPalette, TemplatesView, HealthView, DataplaneView, RealmView, WorkOrdersView, DesignView, ApiView, ShipRoomView, CockpitView, BendSqlView, OvernightView, AnchoringView, LynxView, DesktopView, BridgesView, SubscriptionsView, NewPromptView, GroupPageView.
// Lands: W6 leaf tranches (the seam map may split this feature further; it may not split a single view across features).
// Layer rule (ADR-2 §5): a feature may import lib/, services/, state/,
// components/, hooks/ and its own internals; another feature only through
// that feature's index.ts, with the edge recorded in the seam map.
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
