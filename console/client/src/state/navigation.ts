// state/navigation.ts — the navigation state (ADR-2: UI state layer).
//
// SCAFFOLD (W3 Unit 3): the view-id union below is copied VERBATIM from the
// monolith (client/src/App.tsx, `type TopView`, at the W3 freeze) so the
// registry exists as data before any code moves. The monolith remains the
// live source of the union until the W5/W9 tranches move the view switch
// here; the parity set is 47 views (ADR-5) — the two non-standard routes
// and the sub-views that complete the 47 are reconciled against this union
// at the W4 baseline re-freeze (ADR-4 §5), not invented here.

export type TopView =
  | "tasks"
  | "search"
  | "board"
  | "workbench"
  | "approvals"
  | "dashboards"
  | "anomalies"
  | "enterprise"
  | "design"
  | "overnight"
  | "subscriptions"
  | "templates"
  | "apiSurface"
  | "bendsql"
  | "bridges"
  | "browser"
  | "budgets"
  | "burnGuard"
  | "busHealth"
  | "cockpit"
  | "dataPlane"
  | "decisions"
  | "dependencies"
  | "digest"
  | "fleet"
  | "fleetTelemetry"
  | "health"
  | "ide"
  | "memory"
  | "patterns"
  | "predictedBlocks"
  | "realm"
  | "streaming"
  | "river"
  | "roster"
  | "router"
  | "shipRoom"
  | "timeline"
  | "toolStatus"
  | "uplift"
  | "verify"
  | "workOrders"
  | "anchoring";

/** The 43 top-level view ids, as data (the registry form of the union). */
export const TOP_VIEWS: readonly TopView[] = [
  "tasks",
  "search",
  "board",
  "workbench",
  "approvals",
  "dashboards",
  "anomalies",
  "enterprise",
  "design",
  "overnight",
  "subscriptions",
  "templates",
  "apiSurface",
  "bendsql",
  "bridges",
  "browser",
  "budgets",
  "burnGuard",
  "busHealth",
  "cockpit",
  "dataPlane",
  "decisions",
  "dependencies",
  "digest",
  "fleet",
  "fleetTelemetry",
  "health",
  "ide",
  "memory",
  "patterns",
  "predictedBlocks",
  "realm",
  "streaming",
  "river",
  "roster",
  "router",
  "shipRoom",
  "timeline",
  "toolStatus",
  "uplift",
  "verify",
  "workOrders",
  "anchoring",
];
