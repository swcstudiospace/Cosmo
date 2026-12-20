import { integer, real, sqliteTable, text, uniqueIndex } from "drizzle-orm/sqlite-core";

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
  trackerSync: text("tracker_sync", { mode: "json" }).$type<TrackerSync | null>(),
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
  // The last time the wave's STATUS changed (PR #135 review F-53/F-55).
  // updatedAt is rewritten by Planner moves (resequence/split) that do
  // not change status, so replay and milestone fallbacks must read this
  // column, never updatedAt. Only setWaveStatus (and creation) move it.
  statusChangedAt: integer("status_changed_at", { mode: "timestamp_ms" })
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
      "note",
      "status",
      "chain_genesis",
      "lane_action",
      "edit",
    ],
  }),
  toolStatus: text("tool_status", { enum: ["ok", "error", "running"] }),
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
  options: text("options", { mode: "json" }).$type<ApprovalOption[]>().notNull(),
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
  kind: text("kind", { enum: ["receipt", "ci", "pr", "link", "other"] }).notNull(),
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
  | "fleetHealth"
  | "telemetry"
  | "anomalies"
  | "digestSummary"
  | "patterns";

export const dashboards = sqliteTable("dashboards", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  name: text("name").notNull(),
  pinnedTaskIds: text("pinned_task_ids", { mode: "json" })
    .$type<number[]>()
    .notNull(),
  widgets: text("widgets", { mode: "json" }).$type<DashboardWidget[]>().notNull(),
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
  // Unique (migration 0030, PR #135 review F-41): template names are
  // the library's lookup key, and the constraint makes first-run
  // seeding conflict-tolerant under concurrent reads.
  name: text("name").notNull().unique(),
  shape: text("shape", {
    enum: ["takeover", "fix-forward", "migration", "custom"],
  }).notNull(),
  waveTitles: text("wave_titles", { mode: "json" }).$type<string[]>().notNull(),
  notes: text("notes").notNull().default(""),
  seeded: integer("seeded", { mode: "boolean" }).notNull().default(false),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// Deletion tombstones (PR #135 review F-61): the ids of tasks deleted
// through deleteTask. restoreBackup refuses to resurrect a tombstoned
// id no matter what any snapshot payload contains, so the F-21 erasure
// guarantee does not depend on scrub timing or backup races.
export const deletedTasks = sqliteTable("deleted_tasks", {
  taskId: integer("task_id").primaryKey(),
  deletedAt: integer("deleted_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});

// One-row library bookkeeping (PR #135 review F-27): whether the
// built-in templates have ever been seeded. The marker outlives the
// templates themselves, so an owner who deletes every template has
// emptied the library for good — seeding is a first-run event, not a
// refill whenever the table happens to be empty.
export const libraryState = sqliteTable("library_state", {
  id: integer("id").primaryKey(),
  templatesSeeded: integer("templates_seeded", { mode: "boolean" })
    .notNull()
    .default(false),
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
}, (t) => [
  // Sequence numbers are the bus's ordering guarantee (PR #135 review
  // F-1): global_seq is unique across the log and (task_id, task_seq) is
  // unique per task, so a duplicate sequence can never be stored — a
  // racing append fails and dead-letters instead of silently corrupting
  // the exactly-once cursors consumers rely on.
  uniqueIndex("bus_events_global_seq_unique").on(t.globalSeq),
  uniqueIndex("bus_events_task_seq_unique").on(t.taskId, t.taskSeq),
]);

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
  key: "omega-prime" | "realm" | "core" | "ultrathink";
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
export const swarmLinks = sqliteTable(
  "swarm_links",
  {
    id: integer("id").primaryKey({ autoIncrement: true }),
    taskId: integer("task_id").notNull(),
    correlationId: text("correlation_id").notNull(),
    createdAt: integer("created_at", { mode: "timestamp_ms" })
      .notNull()
      .$defaultFn(() => new Date()),
  },
  // One link per (task, correlation) pair (PR #135 review F-90):
  // linkTaskSwarm's idempotence is structural, not check-then-insert.
  (t) => [uniqueIndex("swarm_links_task_correlation_unique").on(t.taskId, t.correlationId)],
);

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
export type CiJob = {
  name: string;
  status: string;
  conclusion: string | null;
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
export const threadEntries = sqliteTable("thread_entries", {
  id: integer("id").primaryKey({ autoIncrement: true }),
  taskId: integer("task_id").notNull(),
  kind: text("kind", {
    enum: [
      "prompt",
      "uplift",
      "tool_call",
      "update",
      "reply",
      "note",
      "status",
      "chain_genesis",
      "lane_action",
      "edit",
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
  // Audit-chain hashes (Wave 4): hex SHA-256. Null on every entry created
  // before the task's chain started — pre-chain history is never rewritten
  // or backfilled. For chained entries, entryHash covers
  // prevHash + id + kind + author + createdAt + body + toolName + toolStatus.
  prevHash: text("prev_hash"),
  entryHash: text("entry_hash"),
  createdAt: integer("created_at", { mode: "timestamp_ms" })
    .notNull()
    .$defaultFn(() => new Date()),
});
