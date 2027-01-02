import {
  index,
  integer,
  real,
  sqliteTable,
  text,
  uniqueIndex,
} from "drizzle-orm/sqlite-core";

// External tracker sync state (Wave 5): the last recorded Linear + Notion
// state for a task, so drift between this Space and the external trackers
// is visible and auditable. Null until the first recordTrackerSync call.
export type TrackerSync = {
  linear: {
    issueId: string;
    url: string;
    status: string;
    statusType: string;
  } | null;
  notion: {
    pageId: string;
    url: string;
    title: string;
  } | null;
  checkedAt: string;
  verdict: "in-sync" | "conflict" | "unknown";
  note: string;
};

// One tracked programme per /gsd-poteto prompt (or any agent prompt the user
// wants followed end-to-end). The original prompt and its uplifted version
// live here and also open the thread as its first entries.
export const tasks = sqliteTable("tasks", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  // Human-facing follow-up ID in the form 000-000-000, assigned in
  // creation order (the oldest task is 000-000-000) so a task can be
  // named in chat and followed up by this ID alone. It sits alongside
  // the integer id, never replaces it. Null only on rows that predate
  // the assignment (the backfill migration fills every existing row).
  followId: text("follow_id"),
  title: text("title").notNull(),
  prompt: text("prompt").notNull(),
  upliftedPrompt: text("uplifted_prompt"),
  // Manual status set through the Space or by the agent; when null the
  // status is derived from the waves. An override never hides the wave
  // counts — the status line always shows how many waves are ticked.
  statusOverride: text("status_override", {
    enum: ["waiting", "running", "blocked", "done"],
  }),
  // Per-task staleness SLA in minutes. Null means use the global default
  // (120 minutes) at read time in actions.ts.
  slaLimitMinutes: integer("sla_limit_minutes"),
  // HITL waiting law: a task in WAITING must carry a waitingKind and a
  // waitingRef — "hitl" with the open card's id, or a no-question reason
  // kind ("dependency" | "provider-window" | "owner-order") with the
  // waiting_reasons row id. "defect" is the stored marker for a wait that
  // arrived with neither (the save is never refused; the defect renders).
  // waitingReason carries the reason text denormalized onto the task so
  // board export and sentinels read it without a join. All null for tasks
  // that are not waiting.
  waitingKind: text("waiting_kind", {
    enum: ["hitl", "dependency", "provider-window", "owner-order", "defect"],
  }),
  waitingRef: integer("waiting_ref"),
  waitingReason: text("waiting_reason"),
  // SDLC Kanban board layer: the task's stored board column, set only by
  // setBoardState (which also appends the status entry recording the
  // move). This is a lifecycle layer ON TOP of the status vocabulary —
  // statusOverride and the wave-derived status are never touched by it,
  // so every existing status consumer keeps working byte-for-byte. All
  // three fields are null until the first setBoardState call; reads fall
  // back to the server-side derivation (effectiveBoardColumn).
  boardColumn: text("board_column", {
    enum: [
      "planning",
      "running",
      "blocked",
      "waiting",
      "review",
      "merging",
      "merged",
      "done",
    ],
  }),
  boardReason: text("board_reason"),
  boardUpdatedAt: integer("board_updated_at", { mode: "timestamp_ms" }),
  // Tamper-evident audit chain head (Wave 4). Once a task's chain is
  // started by initChain, every new thread entry is hash-chained and these
  // columns track the chain's head: the entry id and entryHash of the most
  // recent chained entry, the genesis entry id, and the genesis checkpoint
  // digest (the genesis entry's prevHash). All null until the chain starts.
  // verifyChain compares this stored head against the actual last chained
  // entry and reports a mismatch instead of trusting it blindly.
  chainHeadHash: text("chain_head_hash"),
  chainHeadEntryId: integer("chain_head_entry_id"),
  chainGenesisEntryId: integer("chain_genesis_entry_id"),
  chainCheckpoint: text("chain_checkpoint"),
  // Wave 5: external tracker sync record (Linear + Notion), stored as JSON.
  // Null for every existing task until a sync check is recorded.
  trackerSync: text("tracker_sync", {
    mode: "json",
  }).$type<TrackerSync | null>(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// The wave TODO for a task. A task only reads as complete when every wave is
// done; the derived status is computed in actions.ts, never stored.
export const waves = sqliteTable("waves", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  position: integer("position").notNull(),
  title: text("title").notNull(),
  detail: text("detail").notNull().default(""),
  status: text("status", { enum: ["pending", "running", "done", "blocked"] })
    .notNull()
    .default("running"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Saved search filters (Wave 7): named global-search queries the user can
// re-run from the search UI. taskId / kind / toolStatus are optional
// refinements; null means "any".
export const searchFilters = sqliteTable("search_filters", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  query: text("query").notNull(),
  taskId: integer("task_id"),
  kind: text("kind", {
    enum: [
      "prompt",
      "uplift",
      "tool_call",
      "update",
      "reply",
      // Kept in step with the thread-entry kind vocabulary (W5-U2):
      // a saved filter may target reply_response entries too.
      "reply_response",
      "note",
      "status",
      "chain_genesis",
      "lane_action",
      "edit",
      "hitl_card",
      "decision",
    ],
  }),
  toolStatus: text("tool_status", { enum: ["ok", "error", "running"] }),
  // Search uplift (a-search): the composable filter set grew a task-status
  // refinement and an entry date range. All three are additive nullable
  // columns — filters saved before this build keep NULL here, which reads
  // as "any" exactly like the older optional refinements. dateFrom /
  // dateTo store the raw bound the user picked (a YYYY-MM-DD day or a
  // full ISO instant); searchEntries interprets them at read time.
  taskStatus: text("task_status", {
    enum: ["waiting", "running", "blocked", "done"],
  }),
  dateFrom: text("date_from"),
  dateTo: text("date_to"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Named full-Space snapshots (Wave 8): a backup is one row whose payload
// is the JSON of the full export (tasks, waves, thread entries, saved
// search filters, tracker-sync records) at backup time. Restore is
// additive-safe and never deletes rows absent from the snapshot.
export const snapshots = sqliteTable("snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  payload: text("payload").notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// One option on a stored approval: what the owner would be choosing, and
// what choosing it sets in motion.
export type ApprovalOption = {
  label: string;
  consequence: string;
};

// Approval inbox (Wave 11): a stored owner decision queued against a task.
// Raised by raiseApproval, ruled on by resolveApproval. status starts
// "pending"; a resolution records the chosen option (label, and its index
// when the ruling picked one of the offered options), the owner's note,
// when it was ruled, and the thread entry the ruling was recorded on.
// Derived approvals (blocked tasks whose latest status entry reads as
// awaiting an owner decision) are computed at read time in listApprovals
// and are never stored here.
export const approvals = sqliteTable("approvals", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  question: text("question").notNull(),
  options: text("options", { mode: "json" })
    .$type<ApprovalOption[]>()
    .notNull(),
  // Index into options of the recommended choice; null when none was given.
  recommendedOption: integer("recommended_option"),
  context: text("context").notNull().default(""),
  status: text("status", { enum: ["pending", "resolved"] })
    .notNull()
    .default("pending"),
  chosenOption: text("chosen_option"),
  chosenOptionIndex: integer("chosen_option_index"),
  resolutionNote: text("resolution_note"),
  resolutionEntryId: integer("resolution_entry_id"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  resolvedAt: integer("resolved_at", { mode: "timestamp_ms" }),
});

// Budgets + circuit breakers (Wave 12): at most one budget per task. Any
// subset of the three thresholds may be set, but at least one must be
// non-null (enforced in setBudget). Usage is never stored — getBudgets
// computes it at read time from the entry log (tool-call count, error
// rate, elapsed minutes since this row was created) and reports state
// "tripped" when usage exceeds a set threshold. Acknowledging a trip
// records a lane_action dispatch entry on the task thread; it never
// changes the task's status by itself.
export const budgets = sqliteTable("budgets", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull().unique(),
  maxCalls: integer("max_calls"),
  maxErrorRate: real("max_error_rate"),
  maxDurationMinutes: integer("max_duration_minutes"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Gate evidence (Wave 14): a piece of evidence pinned to one specific
// thread entry — a receipt, a CI run, a PR, a link, or free text. The URL
// is stored exactly as given and is never fetched or validated as live by
// the Space; the thread renders it as recorded. taskId is denormalized
// from the entry so evidence can be listed per task without a join.
export const evidence = sqliteTable("evidence", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  entryId: integer("entry_id").notNull(),
  taskId: integer("task_id").notNull(),
  kind: text("kind", {
    enum: ["receipt", "ci", "pr", "link", "other"],
  }).notNull(),
  label: text("label").notNull(),
  url: text("url"),
  textValue: text("text_value"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Decision log (Wave 15): an immutable record of rulings. A decision is
// appended by recordDecision, or automatically when an approval is
// resolved via resolveApproval (ruling = the chosen option, context =
// the approval question). There is deliberately NO update or delete path
// for decisions — the log is append-only so a ruling, once recorded,
// stands as written. taskId is nullable: a ruling may be fleet-wide.
// sourceEntryId optionally points at the thread entry that evidences it.
export const decisions = sqliteTable("decisions", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id"),
  ruling: text("ruling").notNull(),
  context: text("context").notNull().default(""),
  decidedBy: text("decided_by").notNull(),
  sourceEntryId: integer("source_entry_id"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// One check inside a stored probe run (Wave 15).
export type ProbeCheck = {
  id: "chain_integrity" | "action_roundtrip" | "scaffold" | "data_integrity";
  label: string;
  passed: boolean;
  evidence: string;
};

// Regression watch (Wave 15): one row per runProbe execution. The probe
// runs synthetic self-checks against the Space's own machinery (chain
// integrity, action round-trip consistency, scaffold contract, data
// integrity) and stores the per-check verdicts plus a summary. The
// Space's reported health is derived from the LATEST probe only —
// operational when every check passed, degraded when any failed — and
// getProbeStatus reports "no probe run yet" when this table is empty
// rather than claiming health it has not measured.
export const probes = sqliteTable("probes", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  checks: text("checks", { mode: "json" }).$type<ProbeCheck[]>().notNull(),
  summary: text("summary").notNull(),
  passedCount: integer("passed_count").notNull(),
  totalCount: integer("total_count").notNull(),
  health: text("health", { enum: ["operational", "degraded"] }).notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Subscriptions (Wave 16): a named subscriber following one task for the
// only two event classes that exist — milestones (a wave ticked done) and
// blocks (the task or a wave going blocked). The feed is never stored: it
// is computed at read time from the task's status entries dated at or
// after this row's createdAt, so a subscription can only ever show events
// that actually happened after it was created.
export const subscriptions = sqliteTable("subscriptions", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  subscriber: text("subscriber").notNull(),
  events: text("events", { mode: "json" })
    .$type<("milestones" | "blocks")[]>()
    .notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Custom dashboards (Wave 18): a saved dashboard is CONFIG ONLY — a name,
// the pinned task ids, and the selected widgets from a fixed set. Widget
// data is never stored here; it is always computed live at read time from
// the same actions the fleet views use (fleet health, telemetry, anomalies,
// digest, patterns).
export type DashboardWidget =
  "fleetHealth" | "telemetry" | "anomalies" | "digestSummary" | "patterns";

export const dashboards = sqliteTable("dashboards", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  category: text("category").notNull().default("Uncategorised"),
  pinnedTaskIds: text("pinned_task_ids", { mode: "json" })
    .$type<number[]>()
    .notNull(),
  widgets: text("widgets", { mode: "json" })
    .$type<DashboardWidget[]>()
    .notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Programme templates (Wave 20): a named, reusable wave list for a
// programme shape. Templates feed the Wave 2 scaffold-programme.py wave
// list when the coordinator scaffolds a new programme — the Space itself
// cannot run the script, so a template is data only. `seeded` marks the
// three built-in templates (takeover, fix-forward, migration) that are
// inserted once at first read when the table is empty, so they are
// distinguishable from templates the user saves.
export type TemplateShape = "takeover" | "fix-forward" | "migration" | "custom";

export const templates = sqliteTable("templates", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  shape: text("shape", {
    enum: ["takeover", "fix-forward", "migration", "custom"],
  }).notNull(),
  waveTitles: text("wave_titles", { mode: "json" }).$type<string[]>().notNull(),
  notes: text("notes").notNull().default(""),
  seeded: integer("seeded", { mode: "boolean" }).notNull().default(false),
  // Usage is counted by the store itself: applyTemplate increments
  // usageCount and stamps lastUsedAt in the same write that creates the
  // task, so the counts the Templates view shows are the store's own
  // record — never used stays 0 / null and renders as "never used".
  usageCount: integer("usage_count").notNull().default(0),
  lastUsedAt: integer("last_used_at", { mode: "timestamp_ms" }),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Harness event bus (Wave 25): an append-only event log living in the
// Space's server layer — the "local-log" transport. Producers and
// consumers only ever touch the transport-agnostic interface in
// actions.ts (emitEvent / readEvents). NATS JetStream is live host-side
// (Wave 27, recorded in transport_status), but the platform boundary
// recorded there keeps this Space's own writes on the local log, which
// remains the audit-chain source of truth.
//
// globalSeq is assigned at insert time in emitEvent (max + 1) and is
// monotonically increasing across the whole bus; taskSeq is the same
// per task. taskId / taskSeq are null only for fleet-wide events
// (decision.recorded with no owning task). Events exist only from this
// wave forward — nothing is ever backfilled for historical entries.
export const BUS_EVENT_TYPES = [
  "task.created",
  // Wave 35: a programme commissioned from inside the Space. The event IS
  // the lane assignment / handoff record — the Space cannot spawn agents,
  // so the commission is queued for the main seat to pick up.
  "task.commissioned",
  // Wave 35: the main seat recorded its pickup of a commissioned task.
  "task.picked_up",
  // Wave 35: a code edit recorded by the working session (recordEditEvent).
  "edit.recorded",
  // Wave 36: a Planner move (resequence / split / owner-switch) recorded
  // via recordPlannerAction.
  "planner.action",
  // Wave 36: a task renamed via renameTask (old → new in the payload).
  "task.renamed",
  "task.status_changed",
  "wave.status_changed",
  "call.started",
  "call.completed",
  "block.entered",
  "block.cleared",
  "ruling.recorded",
  "lane_action.dispatched",
  // Wave 5 (Space task 54): the recorded collection that closes a lane
  // action's intent envelope (collectLaneAction).
  "lane_action.collected",
  "approval.raised",
  "approval.resolved",
  "evidence.attached",
  "decision.recorded",
  "owner.reply_received",
] as const;
export type BusEventType = (typeof BUS_EVENT_TYPES)[number];

export const busEvents = sqliteTable("bus_events", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  globalSeq: integer("global_seq").notNull(),
  taskId: integer("task_id"),
  taskSeq: integer("task_seq"),
  type: text("type", { enum: BUS_EVENT_TYPES }).notNull(),
  schemaVersion: integer("schema_version").notNull().default(1),
  payload: text("payload", { mode: "json" })
    .$type<Record<string, unknown>>()
    .notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Dead-letter queue (Wave 25): an emission that fails (or an event a
// consumer rejects later) lands here with the error and the intended
// event payload, so the underlying action still succeeds. retryDeadLetter
// re-attempts the emission and removes the row on success.
export const deadLetters = sqliteTable("dead_letters", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id"),
  type: text("type").notNull(),
  schemaVersion: integer("schema_version").notNull().default(1),
  payload: text("payload", { mode: "json" })
    .$type<Record<string, unknown>>()
    .notNull(),
  error: text("error").notNull(),
  attempts: integer("attempts").notNull().default(1),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Harness consumers (Wave 26): registered consumers of the Wave 25 event
// bus. A consumer is data — a name, a description, the event types it
// subscribes to (an empty list means every type), a cursor (the last
// globalSeq it has consumed) and a processed total — plus the one generic
// consume mechanism (runConsumers in actions.ts). There are no hard-coded
// one-off consumers: the three built-ins (health-aggregator,
// audit-chain-feeder, replay-feeder) are seeded rows like any other,
// inserted once when the registry is empty and marked seeded: true.
// Cursors move ONLY in runConsumers; nothing else writes them.
export const consumers = sqliteTable("consumers", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull().unique(),
  description: text("description").notNull().default(""),
  // Subscribed bus event types; an empty list subscribes to every type.
  eventTypes: text("event_types", { mode: "json" }).$type<string[]>().notNull(),
  cursor: integer("cursor").notNull().default(0),
  processedTotal: integer("processed_total").notNull().default(0),
  enabled: integer("enabled", { mode: "boolean" }).notNull().default(true),
  seeded: integer("seeded", { mode: "boolean" }).notNull().default(false),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Subscription rules engine (Wave 26): a rule watches the bus through the
// same consume pass. eventTypePattern is one bus event type or "*" for
// every type; taskIdFilter optionally narrows to one task. The only
// action kind in v1 is "thread-note": when runConsumers evaluates an
// event matching an enabled rule it appends ONE note entry to the
// destination task's thread (destinationTaskId, or the event's own task
// when destinationTaskId is null — "same-task").
//
// Exactly-once: each rule carries its own cursor — the highest globalSeq
// the rules engine has evaluated for it — so an event is evaluated
// against a rule exactly once no matter how many consumers run, and a
// re-run with no new events fires nothing. Loop safety: rule notes are
// written as plain thread entries through the same append path logUpdate
// uses, and logUpdate emits no bus event, so a rule note can never
// trigger another rule. Rules ship empty — none are seeded.
export const consumerRules = sqliteTable("consumer_rules", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  eventTypePattern: text("event_type_pattern").notNull(),
  taskIdFilter: integer("task_id_filter"),
  actionKind: text("action_kind", { enum: ["thread-note"] })
    .notNull()
    .default("thread-note"),
  destinationTaskId: integer("destination_task_id"),
  cursor: integer("cursor").notNull().default(0),
  enabled: integer("enabled", { mode: "boolean" }).notNull().default(true),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Transport status (Wave 27): the measured status of the external bus
// transport (NATS JetStream), installed and verified on the host VM
// outside the Space. The Space's server is hosted by the platform and
// cannot open a TCP connection to the VM's loopback listener, so the
// Space does NOT publish to JetStream — this table only records the
// measured status, timestamped and attributed, exactly like the
// trackerSync pattern. Exactly one current record exists: the row with
// id 1, replaced on every recordTransportStatus call. The payload is the
// full record as given (including its recordedAt ISO string).
export type TransportVerification = {
  orderedDelivery: boolean;
  restartReplay: boolean;
  postRestartDelivery: boolean;
  streamMessages: number;
  verifiedAt: string;
};

export type TransportStatusRecord = {
  transport: "nats-jetstream";
  serverVersion: string;
  streamName: string;
  subjects: string[];
  consumers: string[];
  bindAddress: string;
  supervisedBy: string;
  verification: TransportVerification;
  platformBoundary: string;
  recordedBy: string;
  recordedAt: string;
};

export const transportStatus = sqliteTable("transport_status", {
  id: integer("id").primaryKey(),
  payload: text("payload", { mode: "json" })
    .$type<TransportStatusRecord>()
    .notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Tool connectivity (Wave 28): the latest recorded connectivity check for
// each stack tool. The checks themselves run OUTSIDE the Space — the
// connectors' own status checks on the host — and a coordinator or bridge
// records the result here via recordToolStatus, exactly like the
// transport_status / trackerSync pattern. One row per tool key; the
// canonical registry of tool keys lives in code in actions.ts, never in
// data. A tool with no row has never been checked. checkedAt is stamped
// server-side at record time; freshness (15-minute TTL) is computed at
// read time in getToolStatus, never stored.
export const toolStatus = sqliteTable("tool_status", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  toolKey: text("tool_key").notNull().unique(),
  displayName: text("display_name").notNull(),
  status: text("status", {
    enum: ["connected", "degraded", "down", "unknown"],
  }).notNull(),
  detail: text("detail").notNull().default(""),
  checkedBy: text("checked_by").notNull().default(""),
  sourceCheck: text("source_check").notNull().default(""),
  checkedAt: integer("checked_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Tool refresh requests (Wave 28): a single-row flag (id 1) recording that
// a re-check of the stack tools was requested from inside the Space. The
// flag is a REQUEST, not a result: host-side bridges honour it by running
// the connectors' status checks and recording fresh rows via
// recordToolStatus. getToolStatus surfaces it as pendingRefresh.
export const toolRefreshRequests = sqliteTable("tool_refresh_requests", {
  id: integer("id").primaryKey(),
  requestedBy: text("requested_by").notNull().default(""),
  requestedAt: integer("requested_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Tool probe state (live-probes unit): the durable single-flight marker
// for probeToolConnections. A single row (id 1) stamped when a view-open
// probe round is spawned through the host bridge; a marker younger than
// the single-flight window means a probe round is already in flight, so
// no second round is spawned. The row records a spawn, never a result —
// probe results land only via recordToolStatus.
export const toolProbeState = sqliteTable("tool_probe_state", {
  id: integer("id").primaryKey(),
  startedAt: integer("started_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Slash command library (Wave 29): the browsable library of slash commands
// and tools from the four real registries (Omega Prime, Agent Realm, Core,
// Ultrathink). Those registries live host-side where this Space's server
// cannot read them, so — exactly like transport_status / tool_status — the
// library is a coordinator-recorded snapshot: a single current record
// (the row with id 1) replaced wholesale on every recordSlashLibrary call.
// The payload is the full snapshot as recorded, including its recordedAt
// ISO string, recordedBy and sourceNote. Nothing is seeded: with no row,
// getSlashLibrary returns { recorded: false } and the Commands view shows
// its empty state.
export type SlashLibraryEntry = {
  name: string;
  description?: string;
  meta?: string;
};

export type SlashLibrarySource = {
  key: "omega-prime" | "realm" | "core" | "ultrathink" | "claude-code";
  title: string;
  kindNote: string;
  entries: SlashLibraryEntry[];
  sourceDetail: string;
  generatedNote: string;
};

export type SlashLibraryRecord = {
  sources: SlashLibrarySource[];
  recordedBy: string;
  sourceNote: string;
  recordedAt: string;
};

export const slashLibrary = sqliteTable("slash_library", {
  id: integer("id").primaryKey(),
  payload: text("payload", { mode: "json" })
    .$type<SlashLibraryRecord>()
    .notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Swarm snapshots (Wave 30): coordinator-recorded snapshots of the live
// swarm state, read host-side via the custom.swarm connector (swarm_live /
// swarm_status / swarm_verify). The connector exposes reads only — no
// subscription or push surface — and this Space's server cannot call it,
// so, exactly like transport_status / tool_status / slash_library, the
// state arrives as recorded snapshots. Unlike those single-record tables,
// rows here are APPENDED, never replaced: the sequence of snapshots for a
// correlation is the stream record, and getSwarmStatus derives the latest
// per correlation at read time. recordedAt is stamped server-side at
// record time; staleness is computed at read time, never stored.
export type SwarmCounts = {
  running: number;
  queued: number;
  waiting: number;
  completed: number;
  failed: number;
  cancelled: number;
  timedOut: number;
  stalled: number;
};

export type SwarmLane = {
  runId: string;
  taskId: string;
  agent: string;
  state: string;
  stalled: boolean;
};

export type SwarmTaskState = {
  taskId: string;
  agent: string;
  state: string;
  // Proof verdicts exactly as recorded (gate name → verdict). An empty
  // object means no verdicts were recorded in this snapshot — the UI
  // renders that as such and never invents a verdict.
  verdicts: Record<string, string>;
  missingGates: string[];
};

export const swarmSnapshots = sqliteTable("swarm_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  correlationId: text("correlation_id").notNull(),
  // The swarm's own sequence number from swarm_live.
  seq: integer("seq").notNull(),
  swarmState: text("swarm_state").notNull(),
  counts: text("counts", { mode: "json" }).$type<SwarmCounts>().notNull(),
  lanes: text("lanes", { mode: "json" }).$type<SwarmLane[]>().notNull(),
  tasks: text("tasks", { mode: "json" }).$type<SwarmTaskState[]>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Swarm links (Wave 30): a stored link between a Space task and a swarm
// correlation, so the task detail can render that correlation's latest
// snapshot. Links are data (created/removed via linkTaskSwarm /
// unlinkTaskSwarm) — never a hard-coded mapping in code. At most one row
// per (taskId, correlationId) pair; linkTaskSwarm is idempotent.
export const swarmLinks = sqliteTable("swarm_links", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  correlationId: text("correlation_id").notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Substrate links (Wave 31): a stored link between a Space task and the
// Substrate surface it works against. At most one link per task (taskId
// unique): substrateRef is a free-text ref naming the Substrate repo key /
// session lane / bank the task works against, exactly as recorded.
export const substrateLinks = sqliteTable("substrate_links", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull().unique(),
  substrateRef: text("substrate_ref").notNull(),
  note: text("note").notNull().default(""),
  createdBy: text("created_by").notNull().default(""),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Substrate access events (Wave 31): an append-only log of real Substrate
// dataplane/resource accesses, recorded by the coordinator/bridges from
// calls made host-side via the custom.substrate connector (session briefs,
// memory search/recall, graph + planning status, docs/corpus search — the
// connector exposes no push feed, so nothing arrives unrecorded). Events
// are never edited or deleted, and recording one writes NO thread entry —
// the task's Substrate panel is the surface. recordedAt is stamped
// server-side at record time.
export const SUBSTRATE_EVENT_KINDS = [
  "brief",
  "memory-search",
  "memory-recall",
  "graph",
  "planning",
  "corpus",
  "checkpoint",
  "other",
] as const;
export type SubstrateEventKind = (typeof SUBSTRATE_EVENT_KINDS)[number];

export const substrateEvents = sqliteTable("substrate_events", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  kind: text("kind", { enum: SUBSTRATE_EVENT_KINDS }).notNull(),
  summary: text("summary").notNull(),
  sourceTool: text("source_tool").notNull(),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Session Lane snapshots (Wave 31): coordinator-recorded snapshots of the
// Substrate Session Lane queue state, read host-side by the bridge from
// the lane's own reads. custom.substrate exposes NO steering surface, so
// these snapshots are the closest evidenced proxy for "Live Session
// Steering" — rows are APPENDED, never replaced, and getLaneStatus derives
// the latest per queueKey at read time. recordedAt is stamped server-side.
export type LaneCounts = {
  open: number;
  claimed: number;
  done: number;
  failed: number;
  total: number;
};

export const laneSnapshots = sqliteTable("lane_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  queueKey: text("queue_key").notNull(),
  counts: text("counts", { mode: "json" }).$type<LaneCounts>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Uplift graphs (Wave 32): coordinator-recorded snapshots of an Ultrathink
// uplift loop's Graph of Thought (nodes/edges) and wave tree. The loop
// runs host-side (custom.ultrathink over SSH; the loop driver writes the
// graph as it runs) and this Space's server cannot poll it, so — exactly
// like swarm_snapshots / lane_snapshots — snapshots arrive as records and
// rows here are APPENDED, never replaced: multiple snapshots per session,
// and the sequence shows the graph growing. taskId is nullable: an uplift
// session may not belong to a Space task. recordedAt is stamped
// server-side at record time; age is computed at read time, never stored.
// Node/wave statuses are stored exactly as recorded — a node without a
// status renders neutral in the visualiser, never an invented one.
export type UpliftGraphNode = {
  id: string;
  label: string;
  kind?: string;
  status?: string;
};

export type UpliftGraphEdge = {
  from: string;
  to: string;
};

export type UpliftGraphWave = {
  title: string;
  status?: string;
};

export const upliftGraphs = sqliteTable("uplift_graphs", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  sessionId: text("session_id").notNull(),
  taskId: integer("task_id"),
  phase: text("phase").notNull(),
  nodes: text("nodes", { mode: "json" }).$type<UpliftGraphNode[]>().notNull(),
  edges: text("edges", { mode: "json" }).$type<UpliftGraphEdge[]>().notNull(),
  waves: text("waves", { mode: "json" }).$type<UpliftGraphWave[]>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// CI snapshots (Wave 33): coordinator-recorded GitHub Actions state for a
// programme's PRs. The state is read host-side by the coordinator via the
// gh API (bounded reads at record time — the Space itself makes NO gh
// calls, holds no tokens and runs no polling). Rows are APPENDED, never
// replaced: the sequence of snapshots per repo+PR is the record, and
// getCiStatus derives the latest per repo+PR at read time. checksSummary
// is computed by the CALLER from the jobs/checks it read and stored
// exactly as recorded. driverVerdict is stored only when the coordinator
// supplies one evidenced from the programme's own record (a PR comment /
// gate record) — the Space never computes or invents a verdict.
// taskId is a nullable link to the Space task the PR belongs to.
export type CiStep = {
  name: string;
  status: string;
  conclusion: string | null;
};

export type CiJob = {
  name: string;
  status: string;
  conclusion: string | null;
  // Represented-waits build (additive, optional): the job's steps as read
  // by the seat. Old snapshots carry no steps and are unaffected.
  steps?: CiStep[];
};

export type CiChecksSummary = {
  total: number;
  passed: number;
  failed: number;
  pending: number;
};

export const ciSnapshots = sqliteTable("ci_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  repo: text("repo").notNull(),
  // Null for branch-level runs that are not tied to a PR.
  prNumber: integer("pr_number"),
  runId: text("run_id").notNull(),
  workflowName: text("workflow_name").notNull(),
  status: text("status", {
    enum: ["queued", "in_progress", "completed"],
  }).notNull(),
  conclusion: text("conclusion"),
  headSha: text("head_sha").notNull().default(""),
  jobs: text("jobs", { mode: "json" }).$type<CiJob[]>().notNull(),
  checksSummary: text("checks_summary", { mode: "json" })
    .$type<CiChecksSummary>()
    .notNull(),
  driverVerdict: text("driver_verdict"),
  driverNote: text("driver_note"),
  // Represented-waits build (additive, optional): the Actions run's own
  // start time as recorded by the seat (ISO string), for elapsed; and
  // readError — set when the seat's latest read of this run FAILED (the
  // honest unreachable signal). Both null on old snapshots.
  startedAt: text("started_at"),
  readError: text("read_error"),
  taskId: integer("task_id"),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// IDE shell (Wave 34): recorded repo tree snapshots. The coordinator
// browses the VPS ~/src/repos tree over the existing SSH channel and
// records snapshots here — append-only, never replaced. entries is a flat
// list; the client builds the tree.
export type RepoTreeEntry = {
  path: string;
  kind: "dir" | "file";
  sizeBytes?: number;
};

export const repoTrees = sqliteTable("repo_trees", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  rootLabel: text("root_label").notNull(),
  entries: text("entries", { mode: "json" }).$type<RepoTreeEntry[]>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// IDE shell (Wave 34): recorded file contents, read-only. One row per
// (rootLabel, path) — latest record wins, enforced by the unique index
// and upsert in recordRepoFile. content is capped at 100 KB by the
// record action. truncated is set by the caller when it truncated.
export const repoFiles = sqliteTable("repo_files", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  rootLabel: text("root_label").notNull(),
  path: text("path").notNull(),
  content: text("content").notNull(),
  truncated: integer("truncated", { mode: "boolean" }).notNull().default(false),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// IDE shell (Wave 34): terminal requests — a request surface only. This
// Space executes NOTHING: a request is queued here and executed by a
// Muse session over the existing SSH channel under normal approval
// gates. status starts "queued"; recordTerminalResult completes it once
// (done/error/refused) and a completed request is never overwritten.
export const terminalRequests = sqliteTable("terminal_requests", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  command: text("command").notNull(),
  cwd: text("cwd"),
  requestedBy: text("requested_by").notNull().default(""),
  status: text("status", { enum: ["queued", "done", "error", "refused"] })
    .notNull()
    .default("queued"),
  output: text("output"),
  recordedBy: text("recorded_by"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  completedAt: integer("completed_at", { mode: "timestamp_ms" }),
});

// Issue trees (Wave 36): coordinator-recorded snapshots of a task's
// Linear / Notion issue hierarchy, read host-side via the tracking gateway
// and recorded here — the Space has no live connector access. Rows are
// APPENDED, never replaced: the sequence is the record, and the latest row
// for a task wins for display. Issues are nested: each node carries its
// Linear key/title/url, an optional Notion url, an optional status, and
// its children in the same shape. Nothing is seeded — the store ships
// empty and an unrecorded task renders an honest empty state.
export type IssueTreeNode = {
  key: string;
  title: string;
  url: string;
  notionUrl?: string;
  status?: string;
  children: IssueTreeNode[];
};

export const issueTrees = sqliteTable("issue_trees", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  issues: text("issues", { mode: "json" }).$type<IssueTreeNode[]>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  sourceNote: text("source_note").notNull().default(""),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Data plane snapshots (Wave 37): coordinator-recorded state of the
// programme's data stores, read host-side through the sanctioned
// connectors and recorded here — the Space holds no credentials and
// makes no external calls. Rows are APPENDED, never replaced: the
// sequence of snapshots per store is the record, and getDataplaneStatus
// derives the latest per store at read time. metrics is a free-form
// key/number map stored exactly as recorded. recordedAt is stamped
// server-side at record time; age is computed at read time, never stored.
export const DATAPLANE_STORE_KEYS = [
  "timescaledb",
  "databend",
  "automq",
  "greptimedb",
  "nats-jetstream",
] as const;
export type DataplaneStoreKey = (typeof DATAPLANE_STORE_KEYS)[number];

export const DATAPLANE_STATES = [
  "up",
  "down",
  "degraded",
  "unmeasured",
] as const;
export type DataplaneState = (typeof DATAPLANE_STATES)[number];

export const dataplaneSnapshots = sqliteTable("dataplane_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  storeKey: text("store_key", { enum: DATAPLANE_STORE_KEYS }).notNull(),
  state: text("state", { enum: DATAPLANE_STATES }).notNull(),
  detail: text("detail").notNull().default(""),
  metrics: text("metrics", { mode: "json" })
    .$type<Record<string, number>>()
    .notNull()
    .default({}),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Realm snapshots (Wave 37): coordinator-recorded state of Realm
// sandboxes, read host-side through the Realm connector and recorded
// here — this Space does not start or stop sandboxes. Rows are APPENDED,
// never replaced, and getRealmStatus derives the latest per sandboxKey
// at read time. A sandbox with no recorded snapshot is simply absent —
// never invented. recordedAt is stamped server-side.
export const REALM_STATES = [
  "up",
  "down",
  "creating",
  "error",
  "unknown",
] as const;
export type RealmState = (typeof REALM_STATES)[number];

export const realmSnapshots = sqliteTable("realm_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  sandboxKey: text("sandbox_key").notNull(),
  state: text("state", { enum: REALM_STATES }).notNull(),
  detail: text("detail").notNull().default(""),
  sessionId: text("session_id"),
  host: text("host"),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Core work orders (Wave 37): records of Core work orders as recorded by
// the executing host. Core's runner is the single writer of run records;
// this desk only stores what hosts record here. Rows are APPEND-ONLY: an
// order's history is its record sequence, and getCoreOrders derives each
// order's latest state at read time. taskId is an optional link to the
// Space task the order belongs to. recordedAt is stamped server-side.
export const CORE_ORDER_STATES = [
  "dispatched",
  "running",
  "gated",
  "done",
  "failed",
  "unknown",
] as const;
export type CoreOrderState = (typeof CORE_ORDER_STATES)[number];

export const coreOrders = sqliteTable("core_orders", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  orderRef: text("order_ref").notNull(),
  title: text("title").notNull(),
  state: text("state", { enum: CORE_ORDER_STATES }).notNull(),
  detail: text("detail").notNull().default(""),
  taskId: integer("task_id"),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Browser pages: pages read by a host-side browser session and recorded
// here. Append-only — recording the same URL again adds a newer record;
// getBrowserPages derives the latest per URL at read time.
export const browserPages = sqliteTable("browser_pages", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  url: text("url").notNull(),
  title: text("title").notNull().default(""),
  extract: text("extract").notNull().default(""),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Router status: the recorded Ultrathink router configuration summary.
// Single current record (id 1), replaced on each recordRouterStatus call,
// following the transport_status pattern. The payload is the full record
// as given, including its recordedAt ISO string.
export type RouterStatusRecord = {
  configSummary: string;
  note: string;
  recordedBy: string;
  recordedAt: string;
};

export const routerStatus = sqliteTable("router_status", {
  id: integer("id").primaryKey(),
  payload: text("payload", { mode: "json" })
    .$type<RouterStatusRecord>()
    .notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// The chat thread: the prompt, the uplift, tool calls with their results,
// agent updates, and the user's replies, in the order they happened.
//
// Tool calls have a two-phase lifecycle for realtime display: an entry is
// created at call start with tool_status "running", started_at set and
// completed_at null; on completion the SAME entry is updated with the
// result (body), its final tool_status (ok/error), completed_at and
// duration_ms. call_summary holds what the tool was called with (kept
// separate from the result body once the call lands); heartbeat_at is the
// last sign of life for a running call.
//
// Edit entries (Wave 35, kind "edit"): a code edit recorded by the working
// session via recordEditEvent — tool-call-style, single-phase. call_summary
// holds the edited file's path; body holds the summary followed by the
// unified diff text when one was recorded. Like every entry appended via
// appendEntry, an edit entry joins the Wave 4 audit hash chain once the
// task's chain has started.
export const threadEntries = sqliteTable(
  "thread_entries",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    taskId: integer("task_id").notNull(),
    kind: text("kind", {
      enum: [
        "prompt",
        "uplift",
        "tool_call",
        "update",
        "reply",
        // Reply responses (W5-U2, DESIGN §6e): an agent's answer to one
        // specific owner reply, written by postReplyResponse with the
        // citation line prepended server-side.
        "reply_response",
        "note",
        "status",
        "chain_genesis",
        "lane_action",
        "edit",
        // HITL cards + decisions: a hitl_card entry renders the card stored
        // in hitl_cards (its id is the entry's first body line); a decision
        // entry carries the ruling recorded when a card was answered.
        "hitl_card",
        "decision",
      ],
    }).notNull(),
    author: text("author", { enum: ["user", "agent", "system"] }).notNull(),
    body: text("body").notNull(),
    toolName: text("tool_name"),
    toolStatus: text("tool_status", { enum: ["ok", "error", "running"] }),
    callSummary: text("call_summary"),
    // Multi-agent attribution (Wave 19): optional, recorded only when the
    // caller supplies it at log time (startToolCall / logToolCall). Null
    // means unattributed — existing entries are never backfilled or guessed.
    seat: text("seat"),
    sessionId: text("session_id"),
    model: text("model"),
    startedAt: integer("started_at", { mode: "timestamp_ms" }),
    completedAt: integer("completed_at", { mode: "timestamp_ms" }),
    durationMs: integer("duration_ms"),
    heartbeatAt: integer("heartbeat_at", { mode: "timestamp_ms" }),
    // Tool-call face (Omp Native Port Wave 3, U2.1): additive only, both
    // nullable with no default and never backfilled — pre-migration entries
    // keep NULL forever. exitCode is the process exit code recorded by the
    // completing writer only when the underlying call actually returned
    // one (null means "no exit code exists for this call", never exit 0);
    // batchId is the opaque grouping key shared by every tool call issued
    // in one assistant batch, stored at creation and immutable thereafter.
    // Both fields sit OUTSIDE the audit hash input (entryHash covers
    // prevHash + id + kind + author + createdAt + body + toolName +
    // toolStatus), so chained entries verify under the same rule before
    // and after this addition.
    exitCode: integer("exit_code"),
    batchId: text("batch_id"),
    // Audit-chain hashes (Wave 4): hex SHA-256. Null on every entry created
    // before the task's chain started — pre-chain history is never rewritten
    // or backfilled. For chained entries, entryHash covers
    // prevHash + id + kind + author + createdAt + body + toolName + toolStatus.
    prevHash: text("prev_hash"),
    entryHash: text("entry_hash"),
    createdAt: integer("created_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
  },
  (table) => [
    index("thread_entries_task_batch_idx").on(table.taskId, table.batchId),
  ],
);

// Recorded Databend results (BendSQL console): a host-side BendSQL query
// against Databend is executed OUTSIDE the Space; only its query text,
// column names, result rows and recorder are stored here, append-only.
// The Space holds no Databend credentials and runs no SQL. Row values are
// stored exactly as the host-side run returned them (scalar cells only).
export type BendsqlCell = string | number | boolean | null;

export const bendsqlResults = sqliteTable("bendsql_results", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  queryText: text("query_text").notNull(),
  columns: text("columns", { mode: "json" }).$type<string[]>().notNull(),
  rows: text("rows", { mode: "json" }).$type<BendsqlCell[][]>().notNull(),
  recordedBy: text("recorded_by").notNull(),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// WhatsApp notification preferences (Bridges): exactly ONE record — the
// three channel toggles for the host-side WhatsApp notifier. Each save
// replaces the record wholesale and re-stamps updatedAt. The Space sends
// no messages itself; the host-side notifier honours these preferences.
export const notificationPrefs = sqliteTable("notification_prefs", {
  id: integer("id").primaryKey(),
  notifyOnBlock: integer("notify_on_block", { mode: "boolean" })
    .notNull()
    .default(false),
  notifyOnWaveLanded: integer("notify_on_wave_landed", { mode: "boolean" })
    .notNull()
    .default(false),
  notifyOnApproval: integer("notify_on_approval", { mode: "boolean" })
    .notNull()
    .default(false),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Display (view) preferences: exactly ONE record — the user's theme, font
// stack, density, text size, entry-time mode, sidebar state and interface
// sounds. These used to live only in the browser's local storage, which
// the sandboxed frame does not keep between visits, so every reopen reset
// the Display configuration to defaults. The record here is the durable
// source of truth; the browser copy is only a first-paint cache. Each
// save replaces the record wholesale and re-stamps updatedAt.
export const viewPrefs = sqliteTable("view_prefs", {
  id: integer("id").primaryKey(),
  density: text("density", { enum: ["comfortable", "dense"] })
    .notNull()
    .default("dense"),
  fontSize: text("font_size", { enum: ["s", "m", "l"] })
    .notNull()
    .default("m"),
  timeMode: text("time_mode", { enum: ["absolute", "relative"] })
    .notNull()
    .default("absolute"),
  theme: text("theme", { enum: ["emerald", "dark-purple", "system"] })
    .notNull()
    .default("system"),
  fontStack: text("font_stack", {
    enum: ["greptile", "geometric", "system", "mono"],
  })
    .notNull()
    .default("greptile"),
  sidebarCollapsed: integer("sidebar_collapsed", { mode: "boolean" })
    .notNull()
    .default(false),
  sounds: integer("sounds", { mode: "boolean" }).notNull().default(false),
  // SDLC Kanban board: the board columns the user has hidden from the
  // Board view (column keys, e.g. ["planning", "done"]). Additive to the
  // prefs record — carried through recordViewPrefs/getViewPrefs alongside
  // every other field. Null on records saved before the board shipped;
  // reads coalesce null to an empty list.
  boardHiddenColumns: text("board_hidden_columns", { mode: "json" }).$type<
    string[] | null
  >(),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Solana devnet proof anchoring: append-only records of attempts to anchor
// a task's audit-chain head (and genesis digest) to Solana DEVNET as an
// external tamper-evident proof. Submission itself is NOT wired in this
// Space — it needs a devnet keypair the owner has not provided — so rows
// are normally state 'prepared' with txSignature null. A txSignature may
// only ever be stored when the record action's caller supplies a real one
// (a host-side step holding the owner's key); nothing here generates one.
// network is constrained to 'devnet' at the action layer (z.literal).
// — HITL cards + state-change notifications ———————————————————————————————
// The card contract: a card carries 1–4 blocking questions asked together;
// each question has ≥2 options and a recommended option. An answer is a
// ruling: the chosen option per question, recorded on the card and on a
// decision thread entry, permanently visible.
export type HitlOption = {
  id: string;
  label: string;
  consequence: string;
};

export type HitlQuestion = {
  id: string;
  question: string;
  options: HitlOption[];
  recommendedOptionId: string;
};

// The recorded ruling: one chosen option per question, by question id.
export type HitlRulingItem = {
  questionId: string;
  question: string;
  optionId: string;
  optionLabel: string;
};

export type HitlRuling = {
  items: HitlRulingItem[];
};

export const hitlCards = sqliteTable("hitl_cards", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  waveId: integer("wave_id"),
  status: text("status", { enum: ["open", "answered", "archived"] })
    .notNull()
    .default("open"),
  sourceRef: text("source_ref"),
  questions: text("questions", { mode: "json" })
    .$type<HitlQuestion[]>()
    .notNull(),
  ruling: text("ruling", { mode: "json" }).$type<HitlRuling | null>(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  answeredAt: integer("answered_at", { mode: "timestamp_ms" }),
  answeredBy: text("answered_by"),
});
// Lane-action intent envelopes (Runtime Error Handling Wave 5, Space
// task 54): every lane_action dispatch carries an envelope — owner,
// deadline, state, collectedBy — so an uncollected instruction is a
// visible runtime error (census class C1), not a silent wait. One row
// per lane_action entry, stamped by dispatchLaneAction in the same
// operation that appends the entry; collectLaneAction is the only
// writer of the terminal fields. Pre-W5 dispatches have no row and are
// never backfilled or guessed.
export const laneActionEnvelopes = sqliteTable("lane_action_envelopes", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  entryId: integer("entry_id").notNull().unique(),
  taskId: integer("task_id").notNull(),
  owner: text("owner").notNull(),
  deadline: integer("deadline", { mode: "timestamp_ms" }).notNull(),
  state: text("state", {
    enum: ["pending", "claimed", "collected", "dispositioned-dead", "failed"],
  })
    .notNull()
    .default("pending"),
  collectedBy: text("collected_by"),
  collectedAt: integer("collected_at", { mode: "timestamp_ms" }),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  updatedAt: integer("updated_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// No-question waiting reasons: the record a task's waitingRef points at
// when waitingKind is dependency | provider-window | owner-order. The
// reason text is also denormalized onto the task row (waitingReason).
export const waitingReasons = sqliteTable("waiting_reasons", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  kind: text("kind", {
    enum: ["dependency", "provider-window", "owner-order"],
  }).notNull(),
  reason: text("reason").notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// State-change notifications: written by the same server paths that
// mutate task/wave status, one record per transition, deduped by
// (taskId, type, sourceEntryId). type carries the event-taxonomy subject
// string so the later dispatcher consumes these records unchanged.
// severity "high" classes are the ones that also fire desktop
// notifications client-side when permission is granted.
export const notifications = sqliteTable("notifications", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  type: text("type").notNull(),
  severity: text("severity", { enum: ["info", "high"] }).notNull(),
  title: text("title").notNull(),
  body: text("body").notNull(),
  sourceEntryId: integer("source_entry_id"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  readAt: integer("read_at", { mode: "timestamp_ms" }),
});

export const anchorAttempts = sqliteTable("anchor_attempts", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  chainHead: text("chain_head").notNull(),
  genesisDigest: text("genesis_digest").notNull(),
  network: text("network", { enum: ["devnet"] })
    .notNull()
    .default("devnet"),
  state: text("state", {
    enum: ["prepared", "submitted", "confirmed", "failed"],
  }).notNull(),
  txSignature: text("tx_signature"),
  detail: text("detail").notNull().default(""),
  recordedBy: text("recorded_by").notNull(),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Event outbox (Event Architecture Wave 1): one row per domain fact that
// must reach the JetStream bus. The row is written by the same Space
// action that commits the domain change (startToolCall / completeToolCall
// for the tool-call subjects), so a committed fact always has its event —
// at minimum here, unpublished. Host-side drainers read unpublished rows
// via drainOutbox, publish them to the OMEGA stream, and mark them via
// ackOutbox. publishedAt stays null until a drainer acks; attempts counts
// drain hand-outs; lastError records the most recent publish failure.
export const outbox = sqliteTable("outbox", {
  eventId: text("event_id").primaryKey(),
  subject: text("subject").notNull(),
  envelope: text("envelope").notNull(),
  occurredAt: text("occurred_at").notNull(),
  aggregateSeq: integer("aggregate_seq").notNull(),
  publishedAt: text("published_at"),
  attempts: integer("attempts").notNull().default(0),
  lastError: text("last_error"),
});

// Herdr snapshots (herdr Terminal Wave 4): coordinator/lane-recorded
// snapshots of the herdr bridge state, read host-side from the bridge
// (GET /health + GET /sessions on loopback) and recorded here — this
// Space cannot reach the bridge itself. Rows are APPENDED, never
// replaced: getHerdrStatus derives the LATEST snapshot at read time.
// healthJson is the bridge /health payload stored verbatim, or a
// lane-recorded bridge-down record ({bridge: "down", ok: false, detail})
// when the fetch itself failed — recorded honestly, never fabricated.
// sessionsJson is the bridge /sessions array exactly as recorded; a
// session object may carry an extra scrollbackTail text field (the
// recorded scrollback tail for that session). recordedAt is stamped
// server-side at record time; age/freshness are computed at read time.
export type HerdrHealth = Record<string, unknown>;

export type HerdrSession = {
  key: string;
  lane?: string | null;
  space_task?: number | string | null;
  herdr_status?: string | null;
  view_state?: string | null;
  paused?: boolean | null;
  last_activity_at?: string | null;
  last_activity_age_seconds?: number | null;
  poll_error?: string | null;
  scrollbackTail?: string | null;
  [extra: string]: unknown;
};

export const herdrSnapshots = sqliteTable("herdr_snapshots", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
  recordedBy: text("recorded_by").notNull(),
  healthJson: text("health_json", { mode: "json" })
    .$type<HerdrHealth>()
    .notNull(),
  sessionsJson: text("sessions_json", { mode: "json" })
    .$type<HerdrSession[]>()
    .notNull(),
});

// Terminal chunks (herdr Terminal Wave 4): sequenced terminal output
// chunks for herdr sessions, recorded host-side from the bridge's
// /sessions/<key>/stream endpoint and appended here in record order.
// seq is the bridge's per-session sequence number; marker chunks (e.g.
// the TRUNCATED notice served when a read cursor fell behind the
// bridge's ring buffer) carry seq NULL and a marker label instead, and
// render as dividers — never as terminal output. getTerminalStream
// reads by cursor (seq > afterSeq, markers always carried) with a
// limit and a 64 KB per-response byte cap. recordedAt is stamped
// server-side at record time.
export const terminalChunks = sqliteTable(
  "terminal_chunks",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    sessionKey: text("session_key").notNull(),
    seq: integer("seq"),
    marker: text("marker"),
    text: text("text").notNull(),
    recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
  },
  (table) => [
    index("terminal_chunks_session_id_idx").on(table.sessionKey, table.id),
  ],
);

// Terminal input requests (herdr Terminal Wave 6): keystroke requests
// for herdr sessions, recorded through the Space's actions and
// dispatched by a host lane to the bridge's gated POST
// /sessions/<key>/input — this Space never calls the bridge itself.
// payloadJson IS the request, held until dispatched: {text} for the
// send-text channel, {keys} (named/modified key tokens) for the
// send-keys channel; the two channels are never conflated. requestId
// is the caller-supplied idempotency key, unique when present. A row
// starts 'pending' and is completed exactly once by the dispatching
// lane (completeTerminalInput) with outcome 'sent' | 'refused' |
// 'failed' and the dispatcher's detail (bridge error verbatim on
// refusal/failure). createdAt/completedAt are stamped server-side.
// This is a separate surface from the pre-existing terminal_requests
// queue, which is not repurposed.
export type TerminalInputPayload = {
  text: string | null;
  keys: string[] | null;
};

export const terminalInputRequests = sqliteTable(
  "terminal_input_requests",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    sessionKey: text("session_key").notNull(),
    kind: text("kind", { enum: ["text", "keys"] }).notNull(),
    payloadJson: text("payload_json", { mode: "json" })
      .$type<TerminalInputPayload>()
      .notNull(),
    requestId: text("request_id"),
    status: text("status", {
      enum: ["pending", "sent", "refused", "failed"],
    })
      .notNull()
      .default("pending"),
    detail: text("detail"),
    recordedBy: text("recorded_by").notNull(),
    createdAt: integer("created_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
    completedAt: integer("completed_at", { mode: "timestamp_ms" }),
  },
  (table) => [
    uniqueIndex("terminal_input_requests_request_id_idx").on(table.requestId),
    index("terminal_input_requests_session_id_idx").on(
      table.sessionKey,
      table.id,
    ),
  ],
);

// — Peer bridge projection (Dual-Harness, Space task 65) ———————————————————
// The Space projection of the KanbanOS peer bridge (harness-kanbanos-
// bridge.service on this machine, 127.0.0.1:18743). Bridge records are
// owned by the bridge service; the Space PROJECTS, never writes them.
// A host-side lane reads the bridge (GET /health, /provider, /sync,
// /dispatch/<id>, /dispatch/<id>/events) plus the conflicts rows from
// the bridge's Databend table kanbanos_bridge.conflicts, and records
// what it read here — exactly the herdr / tool-status pattern. Snapshot
// rows are APPENDED, never replaced; getBridgeProjection derives the
// latest at read time with age/freshness computed server-side. Events
// are appended per dispatch keyed by the bridge's own seq, so a re-fill
// of the same seq range appends nothing. Nothing is seeded: with no
// snapshot recorded, the Peer Bridge view renders its honest
// not-yet-projected state.
export type BridgePayload = Record<string, unknown>;

export const bridgeProjectionSnapshots = sqliteTable(
  "bridge_projection_snapshots",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
    recordedBy: text("recorded_by").notNull(),
    // The bridge payloads exactly as the lane read them: /health,
    // /provider, /sync, and details — a map of dispatch_id to that
    // dispatch's /dispatch/<id> payload verbatim.
    healthJson: text("health_json", { mode: "json" })
      .$type<BridgePayload>()
      .notNull(),
    providerJson: text("provider_json", { mode: "json" })
      .$type<BridgePayload>()
      .notNull(),
    syncJson: text("sync_json", { mode: "json" })
      .$type<BridgePayload>()
      .notNull(),
    detailsJson: text("details_json", { mode: "json" })
      .$type<Record<string, BridgePayload>>()
      .notNull(),
    // The conflicts array verbatim as the lane read it, and the text
    // naming where the lane read it from (the bridge's Databend table
    // kanbanos_bridge.conflicts — /sync carries no conflicts).
    conflictsJson: text("conflicts_json", { mode: "json" })
      .$type<BridgePayload[]>()
      .notNull(),
    conflictsSource: text("conflicts_source").notNull(),
  },
);

// Bridge events (Dual-Harness): the per-dispatch event stream recorded
// from GET /dispatch/<id>/events, appended in seq order. seq is the
// bridge's per-dispatch sequence number; ts is the bridge's own event
// timestamp, stored verbatim as text. recordBridgeEvents appends only
// events whose seq exceeds the max seq already stored for the
// dispatch, so re-filling the same range is idempotent.
export const bridgeEvents = sqliteTable(
  "bridge_events",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    dispatchId: text("dispatch_id").notNull(),
    seq: integer("seq").notNull(),
    class: text("class").notNull(),
    author: text("author").notNull(),
    payloadJson: text("payload_json", { mode: "json" })
      .$type<BridgePayload>()
      .notNull(),
    ts: text("ts").notNull(),
    recordedAt: integer("recorded_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
  },
  (table) => [
    index("bridge_events_dispatch_seq_idx").on(table.dispatchId, table.seq),
  ],
);

// Bridge action requests (Dual-Harness): the relayed-actions surface —
// the ONLY writes the Peer Bridge view makes, mirroring
// terminal_input_requests (herdr Wave 6) in shape and discipline. A
// request (an HITL answer, or a cancel with a reason) is recorded here
// with status 'pending'; this Space never calls the bridge — a host
// lane relays pending rows to the bridge with the operator token and
// completes each row exactly once via completeBridgeAction with
// outcome 'sent' | 'refused' | 'failed' and the relay detail (bridge
// error verbatim on refusal/failure). payloadJson IS the request text:
// the answer text for 'hitl_answer', the cancel reason for 'cancel'.
// requestId is the caller-supplied idempotency key, unique when
// present. createdAt/completedAt are stamped server-side.
export const bridgeActionRequests = sqliteTable(
  "bridge_action_requests",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    dispatchId: text("dispatch_id").notNull(),
    kind: text("kind", { enum: ["hitl_answer", "cancel"] }).notNull(),
    hitlId: text("hitl_id"),
    payloadJson: text("payload_json", { mode: "json" })
      .$type<string>()
      .notNull(),
    requestId: text("request_id"),
    status: text("status", {
      enum: ["pending", "sent", "refused", "failed"],
    })
      .notNull()
      .default("pending"),
    detail: text("detail"),
    recordedBy: text("recorded_by").notNull(),
    createdAt: integer("created_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
    completedAt: integer("completed_at", { mode: "timestamp_ms" }),
  },
  (table) => [
    uniqueIndex("bridge_action_requests_request_id_idx").on(table.requestId),
    index("bridge_action_requests_dispatch_id_idx").on(
      table.dispatchId,
      table.id,
    ),
  ],
);
