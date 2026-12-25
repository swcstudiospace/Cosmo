// Actions for Agent Tasks. Each /gsd-poteto prompt becomes one task: a chat
// thread (the prompt, the uplifted prompt, tool calls with their results,
// agent and user messages, status changes) plus a wave TODO.
//
// Status honesty rule: a task's status is derived from its waves and reads
// as done only when every wave is ticked. The agent (or the user) can set a
// manual status override — blocked, waiting — but the status line always
// carries the wave tick counts alongside it, so an override can never make
// unfinished work read as finished.

import {
defineAction,
z,
type ActionsModule,
type Ctx,
} from "@hatch/space-sdk";
import { and, asc, desc, eq, getTableColumns, gt, gte, inArray, sql } from "drizzle-orm";
import type { BatchItem } from "drizzle-orm/batch";
import * as schema from "./schema";
import { redactSecrets } from "./redact";
import { planeGetShellPrefs, planeSaveShellPrefs } from "./plane";
import vendoredRegistriesIndex from "../../registries/index.json";
import {
  buildEnteredStatusSteps,
  claimWindowStart,
  deriveStatusFromWaveAggregate,
  emptyEntryAggregate,
  emptyWaveAggregate,
  findEnteredStatuses,
  flattenNoteText,
  lastActivityFromAggregate,
  parseTaskStatusOverride,
  parseWaveTransition,
  sanitizeStructuredText,
  toolCallStatsFromAggregate,
  waveTransitionMatches,
  type EntryAggregate,
  type WaveAggregate,
} from "./logic";

type TaskRow = typeof schema.tasks.$inferSelect;
type WaveRow = typeof schema.waves.$inferSelect;
type EntryRow = typeof schema.threadEntries.$inferSelect;
type EvidenceRow = typeof schema.evidence.$inferSelect;

const waveStatus = z.enum(["pending", "running", "done", "blocked"]);
type WaveStatus = z.infer<typeof waveStatus>;
const taskStatus = z.enum(["waiting", "running", "blocked", "done"]);
type TaskStatus = z.infer<typeof taskStatus>;
const entryKind = z.enum([
  "prompt",
  "uplift",
  "tool_call",
  "update",
  "reply",
  "note",
  "status",
  "chain_genesis",
  "lane_action",
  // Wave 35: a code edit recorded by the working session (recordEditEvent).
  "edit",
]);

const currentActivity = z.object({
  entryId: z.number(),
  toolName: z.string(),
  summary: z.string(),
  startedAt: z.string(),
  lastHeartbeat: z.string(),
}).nullable();

const GLOBAL_SLA_LIMIT_MINUTES = 120;
const FEED_DARK_AFTER_MINUTES = 30;

const livenessState = z.enum(["live", "quiet", "feed-dark", "stalled", "n/a"]);
type LivenessState = z.infer<typeof livenessState>;

const liveness = z.object({
  state: livenessState,
  ageMinutes: z.number(),
  limitMinutes: z.number(),
  feedDarkAfterMinutes: z.number(),
});

// URLs that will be rendered as hrefs are accepted only with an http(s)
// scheme (PR #135 review F-3): a stored javascript:/data: URL must never
// be persisted and handed to the client as a clickable link.
const httpUrl = z
  .string()
  .trim()
  .min(1)
  .max(2000)
  .refine(
    (value) => {
      try {
        const parsed = new URL(value);
        return parsed.protocol === "http:" || parsed.protocol === "https:";
      } catch {
        return false;
      }
    },
    { message: "URL must be an http(s) URL." },
  );

const trackerSync = z.object({
  linear: z
    .object({
      issueId: z.string(),
      url: httpUrl,
      status: z.string(),
      statusType: z.string(),
    })
    .nullable(),
  notion: z
    .object({
      pageId: z.string(),
      url: httpUrl,
      title: z.string(),
    })
    .nullable(),
  checkedAt: z.string(),
  verdict: z.enum(["in-sync", "conflict", "unknown"]),
  note: z.string(),
});
type TrackerSyncInput = z.infer<typeof trackerSync>;

function normalizeTrackerSync(value: unknown): TrackerSyncInput | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "string") {
    try {
      const parsed: unknown = JSON.parse(value);
      const result = trackerSync.safeParse(parsed);
      return result.success ? result.data : null;
    } catch {
      return null;
    }
  }
  const result = trackerSync.safeParse(value);
  return result.success ? result.data : null;
}

const taskSummary = z.object({
  id: z.number(),
  title: z.string(),
  promptPreview: z.string(),
  status: taskStatus,
  statusManual: z.boolean(),
  statusLine: z.string(),
  waveTotal: z.number(),
  wavesDone: z.number(),
  wavesRunning: z.number(),
  wavesBlocked: z.number(),
  entryCount: z.number(),
  replyCount: z.number(),
  createdAt: z.string(),
  updatedAt: z.string(),
  lastActivityAt: z.string(),
  currentActivity,
  slaLimitMinutes: z.number().nullable(),
  liveness,
  trackerSync: trackerSync.nullable(),
});

const waveOut = z.object({
  id: z.number(),
  position: z.number(),
  title: z.string(),
  detail: z.string(),
  status: waveStatus,
  // Wave 36 (Planner): for a blocked wave, the recorded unblock condition —
  // the latest status line that records this wave's block, else its detail,
  // else the task status line. Null for every non-blocked wave. Derived at
  // read time from the thread record; never stored and never invented.
  blockReason: z.string().nullable(),
});

// Wave 36: derive a blocked wave's unblock condition from the record.
// Preference order: (1) the latest status entry naming this wave moving to
// blocked, (2) the latest status/note entry naming this wave + "blocked",
// (3) the wave's own detail when it reads as a block reason, (4) the task
// status line. Returns null when the wave is not blocked.
// True when `title` appears in `body` as a whole phrase — bounded by
// non-alphanumerics or the string edges — so "Build" does not match
// inside "Build API" (PR #135 review F-37).
function mentionsTitleExact(body: string, title: string): boolean {
  const escaped = title.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return new RegExp(`(^|[^A-Za-z0-9])${escaped}([^A-Za-z0-9]|$)`).test(body);
}

function blockReasonForWave(
  wave: WaveRow,
  entryRows: EntryRow[],
  statusLine: string,
): string | null {
  if (wave.status !== "blocked") return null;
  // Planner entries record plan moves, not block reasons — never let one
  // stand in as the unblock condition.
  const desc = [...entryRows]
    .filter((e) => !e.body.startsWith("Planner:"))
    .sort((a, b) => b.id - a.id);
  // Match this wave exactly (PR #135 review F-37): a parsed transition
  // for this wave (by [#id], position fallback), or the full
  // "Wave N —" token — never a bare "Wave N" substring, which made
  // Wave 1 match Wave 10's block entries.
  const exact = desc.find((e) => {
    if (e.kind !== "status" && e.kind !== "note" && e.kind !== "update") return false;
    if (!e.body.toLowerCase().includes("blocked")) return false;
    const parsed = parseWaveTransition(e.body);
    if (parsed && waveTransitionMatches(parsed, wave)) return true;
    return e.body.includes(`Wave ${wave.position} —`);
  });
  if (exact) return exact.body;
  const byTitle = desc.find(
    (e) =>
      (e.kind === "status" || e.kind === "note" || e.kind === "update") &&
      wave.title.length > 0 &&
      mentionsTitleExact(e.body, wave.title) &&
      e.body.toLowerCase().includes("blocked"),
  );
  if (byTitle) return byTitle.body;
  // No any-wave fallback (PR #135 review F-98): another wave's block
  // entry is not this wave's unblock condition — the wave's own detail
  // and the task status line are the honest fallbacks.
  if (wave.detail.trim().length > 0) return wave.detail;
  return statusLine;
}

const entryOut = z.object({
  id: z.number(),
  kind: entryKind,
  author: z.enum(["user", "agent", "system"]),
  body: z.string(),
  toolName: z.string().nullable(),
  toolStatus: z.enum(["ok", "error", "running"]).nullable(),
  callSummary: z.string().nullable(),
  seat: z.string().nullable(),
  sessionId: z.string().nullable(),
  model: z.string().nullable(),
  startedAt: z.string().nullable(),
  completedAt: z.string().nullable(),
  durationMs: z.number().nullable(),
  heartbeatAt: z.string().nullable(),
  prevHash: z.string().nullable(),
  entryHash: z.string().nullable(),
  createdAt: z.string(),
});

function deriveStatus(task: TaskRow, waveRows: WaveRow[]) {
  const total = waveRows.length;
  const done = waveRows.filter((w) => w.status === "done").length;
  const running = waveRows.filter((w) => w.status === "running").length;
  const blocked = waveRows.filter((w) => w.status === "blocked").length;
  const counts = { done, running, blocked, total };
  const ticked = `${done} of ${total} wave${total === 1 ? "" : "s"} ticked`;

  // A manual override leads, but the tick counts stay on the line.
  if (task.statusOverride) {
    const status = task.statusOverride;
    return {
      ...counts,
      status,
      manual: true,
      statusLine:
        status === "done" && total > 0 && done === total
          ? `All ${total} wave${total === 1 ? "" : "s"} complete`
          : `${status.toUpperCase()} — ${ticked}`,
    };
  }

  if (total > 0 && done === total) {
    return {
      ...counts,
      status: "done" as TaskStatus,
      manual: false,
      statusLine: `All ${total} wave${total === 1 ? "" : "s"} complete`,
    };
  }
  if (blocked > 0) {
    const firstBlocked = waveRows.find((w) => w.status === "blocked");
    return {
      ...counts,
      status: "blocked" as TaskStatus,
      manual: false,
      statusLine: `Wave ${firstBlocked?.position ?? "?"} of ${total} BLOCKED — ${ticked}`,
    };
  }
  if (running > 0 || done > 0) {
    const current = waveRows.find((w) => w.status !== "done");
    return {
      ...counts,
      status: "running" as TaskStatus,
      manual: false,
      statusLine:
        total === 0
          ? "No waves yet"
          : `Wave ${current?.position ?? total} of ${total} RUNNING — ${ticked}`,
    };
  }
  return {
    ...counts,
    status: "waiting" as TaskStatus,
    manual: false,
    statusLine: total === 0 ? "No waves yet" : `WAITING — ${ticked}`,
  };
}

function computeCurrentActivity(entryRows: EntryRow[]): z.infer<typeof currentActivity> {
  const running = entryRows
    .filter((e) => e.kind === "tool_call" && e.toolStatus === "running")
    .sort((a, b) => b.id - a.id)[0];
  if (!running) return null;
  const started = running.startedAt ?? running.createdAt;
  const heartbeat = running.heartbeatAt ?? running.startedAt ?? running.createdAt;
  const rawSummary = running.callSummary ?? running.body;
  return {
    entryId: running.id,
    toolName: running.toolName ?? "tool",
    summary: rawSummary.length > 180 ? `${rawSummary.slice(0, 180)}…` : rawSummary,
    startedAt: started.toISOString(),
    lastHeartbeat: heartbeat.toISOString(),
  };
}

function computeLastActivity(task: TaskRow, entryRows: EntryRow[]): Date {
  let latest = task.updatedAt;
  for (const e of entryRows) {
    if (e.createdAt > latest) latest = e.createdAt;
    if (e.completedAt && e.completedAt > latest) latest = e.completedAt;
    if (e.heartbeatAt && e.heartbeatAt > latest) latest = e.heartbeatAt;
  }
  return latest;
}

function computeLiveness(
  task: TaskRow,
  status: TaskStatus,
  lastActivityAt: Date,
  currentActivityValue: z.infer<typeof currentActivity>,
  now: Date = new Date(),
): z.infer<typeof liveness> {
  const limitMinutes = task.slaLimitMinutes ?? GLOBAL_SLA_LIMIT_MINUTES;
  const ageMs = Math.max(0, now.getTime() - lastActivityAt.getTime());
  const ageMinutes = Math.floor(ageMs / 60000);
  let state: LivenessState;
  if (status !== "running") {
    state = "n/a";
  } else if (
    currentActivityValue !== null &&
    // A running call only reads as live while its heartbeat is fresh
    // (PR #135 review F-23): an abandoned call whose heartbeat stopped
    // hours ago falls through to the age-based states below instead of
    // pinning the task LIVE forever.
    now.getTime() - new Date(currentActivityValue.lastHeartbeat).getTime() <=
      FEED_DARK_AFTER_MINUTES * 60000
  ) {
    state = "live";
  } else if (ageMinutes <= FEED_DARK_AFTER_MINUTES) {
    state = "quiet";
  } else if (ageMinutes <= limitMinutes) {
    state = "feed-dark";
  } else {
    state = "stalled";
  }
  return {
    state,
    ageMinutes,
    limitMinutes,
    feedDarkAfterMinutes: FEED_DARK_AFTER_MINUTES,
  };
}

// — Gate evidence (Wave 14) ———————————————————————————————————————————————
// Evidence items pin a receipt, CI run, PR, link, or free-text note to one
// specific thread entry. URLs are stored exactly as given and are never
// fetched or validated as live by the Space; the chip shows the URL as
// recorded.

const evidenceKind = z.enum(["receipt", "ci", "pr", "link", "other"]);

const evidenceOut = z.object({
  id: z.number(),
  entryId: z.number(),
  taskId: z.number(),
  kind: evidenceKind,
  label: z.string(),
  url: z.string().nullable(),
  textValue: z.string().nullable(),
  createdAt: z.string(),
});
type EvidenceOut = z.infer<typeof evidenceOut>;

// Read-side URL check (PR #135 review F-30): write-side validation
// cannot fail closed for rows that predate it or arrive via a backup
// restore, so every URL handed back to a renderer is re-checked here.
function isHttpUrlString(value: string): boolean {
  try {
    const parsed = new URL(value);
    return parsed.protocol === "http:" || parsed.protocol === "https:";
  } catch {
    return false;
  }
}

function toEvidenceOut(e: EvidenceRow): EvidenceOut {
  return {
    id: e.id,
    entryId: e.entryId,
    taskId: e.taskId,
    kind: e.kind,
    label: e.label,
    url: e.url !== null && isHttpUrlString(e.url) ? e.url : null,
    textValue: e.textValue,
    createdAt: e.createdAt.toISOString(),
  };
}

// getTask entries carry their evidence attachments so the thread renders
// the chips pinned under the exact entry that produced them.
const entryWithEvidence = entryOut.extend({ evidence: z.array(evidenceOut) });

function toEntryOut(e: EntryRow): z.infer<typeof entryOut> {
  return {
    id: e.id,
    kind: e.kind,
    author: e.author,
    body: e.body,
    toolName: e.toolName,
    toolStatus: e.toolStatus,
    callSummary: e.callSummary,
    seat: e.seat ?? null,
    sessionId: e.sessionId ?? null,
    model: e.model ?? null,
    startedAt: e.startedAt ? e.startedAt.toISOString() : null,
    completedAt: e.completedAt ? e.completedAt.toISOString() : null,
    durationMs: e.durationMs,
    heartbeatAt: e.heartbeatAt ? e.heartbeatAt.toISOString() : null,
    prevHash: e.prevHash,
    entryHash: e.entryHash,
    createdAt: e.createdAt.toISOString(),
  };
}

async function touchTask(ctx: Ctx, taskId: number) {
  const db = ctx.db<typeof schema>();
  await db
    .update(schema.tasks)
    .set({ updatedAt: new Date() })
    .where(eq(schema.tasks.id, taskId));
}

// Push targeting for the live-update channel: when a mutation lands, the
// daemon broadcasts this invalidation to every open client over the host
// bridge, and each client refetches only the views it is showing. Every
// task-scoped change signals both the fleet list (["tasks"]) and that task's
// detail view (["task", taskId]), so the list view hears about every task
// while a detail view only refetches for its own task.
function invalidateTask(ctx: Ctx, taskId: number) {
  ctx.invalidateQueries({ queryKeys: [["tasks"], ["task", taskId], ["recent-activity"]] });
}

// — Harness event bus (Wave 25) ————————————————————————————————————————————
// The bus lives in this server layer over an append-only local log (the
// bus_events table). Producers call emitEvent; consumers call readEvents
// and track their own cursor. Neither side knows the transport.
// Wave 27: NATS JetStream is installed and verified on the host VM, but
// the Space's server is hosted by the platform and cannot reach the VM's
// loopback listener, so the Space's own writes stay on this local log —
// the measured JetStream status is recorded in transport_status (see
// recordTransportStatus / getTransportStatus) rather than rerouted.
//
// Emission NEVER fails the underlying action: emitEvent catches any
// insert failure and files the intended event in the dead-letter queue
// (dead_letters) with the error, for getDeadLetters / retryDeadLetter.
//
// Sequence assignment: globalSeq = current max + 1 across the bus,
// taskSeq = current max + 1 within the task, both read at insert time.
// The bus starts empty at this wave — no events are fabricated for
// history that predates it.

const busEventType = z.enum(schema.BUS_EVENT_TYPES);
type BusEventType = z.infer<typeof busEventType>;
type BusEventRow = typeof schema.busEvents.$inferSelect;
type DeadLetterRow = typeof schema.deadLetters.$inferSelect;

const BUS_TRANSPORT = "local append-only log";
const BUS_TRANSPORT_NOTE =
  "The bus interface is transport-agnostic: producers emit and consumers read through emitEvent / readEvents only. NATS JetStream is live on the host VM, but this Space's writes stay on the local append-only log — see the Transport section for the recorded status and the platform boundary behind that.";

// — Transport status (Wave 27) ————————————————————————————————————————————
// The measured status of the external NATS JetStream transport on the
// host VM, recorded by recordTransportStatus and read by
// getTransportStatus. The Space never fabricates a status: with no
// record stored, getTransportStatus returns { recorded: false }.
const transportVerification = z.object({
  orderedDelivery: z.boolean(),
  restartReplay: z.boolean(),
  postRestartDelivery: z.boolean(),
  streamMessages: z.number().int().nonnegative(),
  verifiedAt: z.string().min(1),
});

const transportStatusInput = z.object({
  transport: z.literal("nats-jetstream"),
  serverVersion: z
    .string()
    .trim()
    .min(1, "serverVersion is required — the measured NATS server version."),
  streamName: z
    .string()
    .trim()
    .min(1, "streamName is required — the measured JetStream stream name."),
  subjects: z.array(z.string()),
  consumers: z.array(z.string()),
  bindAddress: z.string(),
  supervisedBy: z.string(),
  verification: transportVerification,
  platformBoundary: z.string(),
  recordedBy: z.string().trim().min(1),
});

const transportStatusRecord = transportStatusInput.extend({
  recordedAt: z.string(),
});
type TransportStatusRecordOut = z.infer<typeof transportStatusRecord>;

const transportStatusResponse = z.union([
  z.object({ recorded: z.literal(false) }),
  z.object({ recorded: z.literal(true), status: transportStatusRecord }),
]);
type TransportStatusResponse = z.infer<typeof transportStatusResponse>;

// — Tool connectivity (Wave 28) ————————————————————————————————————————————
// The canonical stack-tool registry, defined in code (not data). The
// checks run OUTSIDE the Space via the connectors' own status checks;
// recordToolStatus stores the latest recorded result per tool and
// getToolStatus joins every registry tool against its stored row. A tool
// with no row is 'unknown' / 'never checked' — never fabricated. A stored
// check older than the TTL (default 15 minutes) is presented as stale:
// effectiveStatus 'unknown' with a 'check stale' detail suffix, so a stale
// green is never shown as a live green.
const TOOL_REGISTRY = [
  { toolKey: "omega-prime", displayName: "Omega Prime" },
  { toolKey: "realm", displayName: "Agent Realm" },
  { toolKey: "swarm", displayName: "Agent Swarm" },
  { toolKey: "substrate", displayName: "Agent Substrate" },
  { toolKey: "ultrathink", displayName: "Ultrathink" },
  { toolKey: "core", displayName: "Core — gsd-poteto" },
  { toolKey: "tracking", displayName: "Tracking Gateway" },
  { toolKey: "omp-bridge", displayName: "Omp Delegation Bridge" },
] as const;

const TOOL_STATUS_TTL_SECONDS = 900;

const toolStatusValue = z.enum(["connected", "degraded", "down", "unknown"]);
type ToolStatusValue = z.infer<typeof toolStatusValue>;

const toolStatusItem = z.object({
  toolKey: z.string(),
  displayName: z.string(),
  // The status exactly as recorded; effectiveStatus is what the UI must
  // show (recorded status while fresh, 'unknown' once past the TTL).
  status: toolStatusValue,
  effectiveStatus: toolStatusValue,
  detail: z.string(),
  checkedAt: z.string().nullable(),
  checkedBy: z.string(),
  sourceCheck: z.string(),
  ageSeconds: z.number().nullable(),
  fresh: z.boolean(),
});
type ToolStatusItemOut = z.infer<typeof toolStatusItem>;

const toolStatusResponse = z.object({
  tools: z.array(toolStatusItem),
  ttlSeconds: z.number(),
  pendingRefresh: z.object({
    requested: z.boolean(),
    requestedAt: z.string().nullable(),
    requestedBy: z.string(),
  }),
});
type ToolStatusResponseOut = z.infer<typeof toolStatusResponse>;

// — Slash command library (Wave 29) ————————————————————————————————————————
// The library of slash commands / tools from the four real registries
// (Omega Prime, Agent Realm, Core, Ultrathink). The registries live
// host-side where this Space's server cannot read them, so the library is
// a coordinator-recorded snapshot in the slash_library table — the same
// pattern as transport_status (Wave 27) and tool_status (Wave 28). A
// refresh is a re-record from a fresh registry read, never a hand-edit,
// and the Space never fabricates entries: with no snapshot stored,
// getSlashLibrary returns { recorded: false }.
const SLASH_LIBRARY_SOURCE_KEYS = ["omega-prime", "realm", "core", "ultrathink"] as const;

const slashLibraryEntry = z.object({
  name: z.string().trim().min(1, "Every library entry needs a name."),
  description: z.string().optional(),
  meta: z.string().optional(),
});

const slashLibrarySource = z.object({
  key: z.enum(SLASH_LIBRARY_SOURCE_KEYS, {
    message: `A library source key must be one of: ${SLASH_LIBRARY_SOURCE_KEYS.join(", ")}.`,
  }),
  title: z.string().trim().min(1, "Every library source needs a title."),
  kindNote: z.string(),
  entries: z
    .array(slashLibraryEntry)
    .min(1, "Every library source must carry at least one entry — an empty entries array is rejected.")
    .max(2000, "A library source carries at most 2000 entries — larger payloads are rejected, not stored (PR #135 review F-11)."),
  sourceDetail: z.string(),
  generatedNote: z.string(),
});

const slashLibraryInput = z.object({
  sources: z
    .array(slashLibrarySource)
    .min(1, "A library snapshot needs at least one source.")
    .max(16, "A library snapshot carries at most 16 sources."),
  recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
  sourceNote: z.string(),
});

const slashLibraryRecord = slashLibraryInput.extend({
  recordedAt: z.string(),
});
type SlashLibraryRecordOut = z.infer<typeof slashLibraryRecord>;

const slashLibraryResponse = z.union([
  z.object({ recorded: z.literal(false) }),
  z.object({ recorded: z.literal(true), library: slashLibraryRecord }),
]);
type SlashLibraryResponse = z.infer<typeof slashLibraryResponse>;

// — Vendored registry pins (Wave 75) ————————————————————————————————————————
// Each project publishes (or exposes) a registry of record; the console
// build vendors a machine-readable commands.manifest.json extracted from
// that registry at a PINNED commit under console/registries/ (mechanism:
// console/scripts/vendor-registries.mjs, pins of record:
// console/registries/pins.json). No submodules — the manifests and this
// index are ordinary committed files, bundled into the server build.
// getVendoredRegistries serves the generated index so the palette can
// display WHICH PINNED VERSION it shows per source. A pin is never the
// live deployed version, and the display says so.
const vendoredRegistry = z.object({
  project: z.string(),
  title: z.string(),
  sourceRepo: z.string(),
  pinnedCommit: z.string().regex(/^[0-9a-f]{40}$/i),
  status: z.enum(["extracted", "gap"]),
  entryCount: z.number().int().nonnegative(),
  extractedAt: z.string(),
  manifest: z.string(),
  note: z.string().optional(),
});
type VendoredRegistryOut = z.infer<typeof vendoredRegistry>;

const vendoredRegistriesResponse = z.object({
  generatedAt: z.string(),
  registries: z.array(vendoredRegistry),
});
type VendoredRegistriesResponse = z.infer<typeof vendoredRegistriesResponse>;

// Fail closed: parse every field of every imported row against
// vendoredRegistry instead of type-casting the index JSON, so a
// malformed pinnedCommit/entryCount/status/etc. in
// registries/index.json throws at load rather than reaching the client.
const VENDORED_REGISTRIES: VendoredRegistryOut[] =
  vendoredRegistriesIndex.registries.map((r) => vendoredRegistry.parse(r));

// — Swarm connection (Wave 30) ————————————————————————————————————————————
// The live swarm state is read host-side via the custom.swarm connector
// (swarm_live: pool counts + lanes; swarm_status: per-correlation tasks
// with states and gate verdicts; swarm_verify: proof verdicts). The
// connector exposes reads only — no subscription/push surface — and this
// Space's server cannot call it, so the state arrives as coordinator-
// recorded snapshots in swarm_snapshots, APPENDED per record (never
// replaced): the sequence of snapshots is the stream record, and
// getSwarmStatus derives each correlation's latest at read time. The
// Space never fabricates a snapshot — an empty store returns an empty
// list. Staleness is computed at read time (ageSeconds); the UI warns
// past 30 minutes.
const swarmCounts = z.object({
  running: z.number().int().nonnegative(),
  queued: z.number().int().nonnegative(),
  waiting: z.number().int().nonnegative(),
  completed: z.number().int().nonnegative(),
  failed: z.number().int().nonnegative(),
  cancelled: z.number().int().nonnegative(),
  timedOut: z.number().int().nonnegative(),
  stalled: z.number().int().nonnegative(),
});

const swarmLane = z.object({
  runId: z.string(),
  taskId: z.string(),
  agent: z.string(),
  state: z.string(),
  stalled: z.boolean(),
});

const swarmTaskState = z.object({
  taskId: z.string(),
  agent: z.string(),
  state: z.string(),
  // Proof verdicts exactly as recorded (gate → verdict); an empty object
  // means no verdicts were recorded in this snapshot.
  verdicts: z.record(z.string(), z.string()),
  missingGates: z.array(z.string()),
});

const swarmSnapshotInput = z.object({
  correlationId: z
    .string()
    .trim()
    .min(1, "correlationId is required — the swarm correlation this snapshot belongs to."),
  seq: z.number().int().nonnegative(),
  swarmState: z.string().trim().min(1, "swarmState is required — the swarm state as read."),
  counts: swarmCounts,
  lanes: z.array(swarmLane).max(2000),
  tasks: z.array(swarmTaskState).max(5000),
  recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
  sourceNote: z.string().default(""),
});

const swarmSnapshotOut = swarmSnapshotInput.extend({
  id: z.number(),
  recordedAt: z.string(),
});
type SwarmSnapshotOut = z.infer<typeof swarmSnapshotOut>;

const swarmCorrelationStatus = z.object({
  correlationId: z.string(),
  latest: swarmSnapshotOut,
  snapshotCount: z.number().int().nonnegative(),
  ageSeconds: z.number().int().nonnegative(),
});
type SwarmCorrelationStatusOut = z.infer<typeof swarmCorrelationStatus>;

const swarmStatusResponse = z.object({
  correlations: z.array(swarmCorrelationStatus),
});
type SwarmStatusResponseOut = z.infer<typeof swarmStatusResponse>;

const swarmLinkOut = z.object({
  id: z.number(),
  taskId: z.number(),
  correlationId: z.string(),
  createdAt: z.string(),
});
type SwarmLinkOut = z.infer<typeof swarmLinkOut>;

// — Substrate connection (Wave 31) ————————————————————————————————————————
// The coordinator works against Substrate host-side via the custom.substrate
// connector (session briefs, memory search/recall, graph + planning status,
// docs/corpus search). The connector exposes NO steering surface and no
// event push, and this Space's server cannot call it — so, following the
// recorded pattern, the Space stores: (1) substrate_links — one link per
// task naming the Substrate repo key / session lane / bank it works
// against; (2) substrate_events — an append-only log of real accesses,
// recorded by the coordinator/bridges from actual calls (recording writes
// NO thread entry; the task's Substrate panel is the surface); and
// (3) lane_snapshots — append-only Session Lane queue snapshots, the
// closest evidenced proxy for "Live Session Steering". Nothing is
// fabricated: no link means no panel data, no events means an empty list,
// and staleness is computed at read time (ageSeconds).
const substrateLinkOut = z.object({
  id: z.number(),
  taskId: z.number(),
  substrateRef: z.string(),
  note: z.string(),
  createdBy: z.string(),
  createdAt: z.string(),
});
type SubstrateLinkOut = z.infer<typeof substrateLinkOut>;

const substrateEventKind = z.enum([
  "brief",
  "memory-search",
  "memory-recall",
  "graph",
  "planning",
  "corpus",
  "checkpoint",
  "other",
]);

const substrateEventOut = z.object({
  id: z.number(),
  taskId: z.number(),
  kind: substrateEventKind,
  summary: z.string(),
  sourceTool: z.string(),
  recordedBy: z.string(),
  recordedAt: z.string(),
  ageSeconds: z.number().int().nonnegative(),
});
type SubstrateEventOut = z.infer<typeof substrateEventOut>;

const substrateEventsResponse = z.object({
  events: z.array(substrateEventOut),
  // The task's total recorded events (not just the returned page).
  totalForTask: z.number().int().nonnegative(),
  // Fleet-wide total across every task.
  fleetCount: z.number().int().nonnegative(),
});
type SubstrateEventsResponseOut = z.infer<typeof substrateEventsResponse>;

const laneCounts = z.object({
  open: z.number().int().nonnegative(),
  claimed: z.number().int().nonnegative(),
  done: z.number().int().nonnegative(),
  failed: z.number().int().nonnegative(),
  total: z.number().int().nonnegative(),
});

const laneSnapshotInput = z.object({
  queueKey: z
    .string()
    .trim()
    .min(1, "queueKey is required — the Session Lane queue this snapshot belongs to."),
  counts: laneCounts,
  recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
  sourceNote: z.string().default(""),
});

const laneSnapshotOut = laneSnapshotInput.extend({
  id: z.number(),
  recordedAt: z.string(),
});
type LaneSnapshotOut = z.infer<typeof laneSnapshotOut>;

const laneQueueStatus = z.object({
  queueKey: z.string(),
  latest: laneSnapshotOut,
  snapshotCount: z.number().int().nonnegative(),
  ageSeconds: z.number().int().nonnegative(),
});
type LaneQueueStatusOut = z.infer<typeof laneQueueStatus>;

const laneStatusResponse = z.object({
  queues: z.array(laneQueueStatus),
});
type LaneStatusResponseOut = z.infer<typeof laneStatusResponse>;

// — Uplift visualiser (Wave 32) ————————————————————————————————————————————
// During an Ultrathink uplift, the loop produces a Graph of Thought
// (nodes/edges) and a wave tree. Those are produced host-side
// (custom.ultrathink over SSH; the loop driver writes them as the loop
// runs) — this Space's server cannot poll the loop. Following the
// recorded pattern, the coordinator records graph snapshots as the loop
// reports them (multiple snapshots per session, appended to
// uplift_graphs — the sequence shows the graph growing) and the Space
// renders them, labelled live-as-reported. Nothing is fabricated: an
// empty store reads empty, and node statuses/colours come only from the
// recorded fields.
const upliftGraphNode = z.object({
  id: z.string().trim().min(1, "Every graph node needs an id."),
  label: z.string(),
  kind: z.string().optional(),
  status: z.string().optional(),
});

const upliftGraphEdge = z.object({
  from: z.string().trim().min(1, "Every graph edge needs a from node id."),
  to: z.string().trim().min(1, "Every graph edge needs a to node id."),
});

const upliftGraphWave = z.object({
  title: z.string().trim().min(1, "Every wave-tree entry needs a title."),
  status: z.string().optional(),
});

const upliftGraphInput = z.object({
  sessionId: z
    .string()
    .trim()
    .min(1, "sessionId is required — the ultrathink session/loop id this snapshot belongs to."),
  taskId: z.number().int().positive().nullable().optional(),
  phase: z
    .string()
    .trim()
    .min(1, "phase is required — a short label like 'planning', 'answering' or 'planned'."),
  nodes: z.array(upliftGraphNode).max(5000).default([]),
  edges: z.array(upliftGraphEdge).max(10000).default([]),
  waves: z.array(upliftGraphWave).max(500).default([]),
  recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
  sourceNote: z.string().default(""),
});

const upliftGraphOut = z.object({
  id: z.number(),
  sessionId: z.string(),
  taskId: z.number().nullable(),
  phase: z.string(),
  nodes: z.array(upliftGraphNode),
  edges: z.array(upliftGraphEdge),
  waves: z.array(upliftGraphWave),
  recordedBy: z.string(),
  sourceNote: z.string(),
  recordedAt: z.string(),
});
type UpliftGraphOut = z.infer<typeof upliftGraphOut>;

const upliftGraphResponse = z.object({
  recorded: z.boolean(),
  // The latest snapshot for the resolved session (null when none).
  snapshot: upliftGraphOut.nullable(),
  // Every snapshot for the resolved session, oldest first — the stepper
  // walks this sequence to show the graph growing.
  snapshots: z.array(upliftGraphOut),
  snapshotCount: z.number().int().nonnegative(),
  ageSeconds: z.number().int().nonnegative().nullable(),
});
type UpliftGraphResponseOut = z.infer<typeof upliftGraphResponse>;

const upliftSessionSummary = z.object({
  sessionId: z.string(),
  taskId: z.number().nullable(),
  phase: z.string(),
  nodeCount: z.number().int().nonnegative(),
  waveCount: z.number().int().nonnegative(),
  snapshotCount: z.number().int().nonnegative(),
  recordedBy: z.string(),
  recordedAt: z.string(),
  ageSeconds: z.number().int().nonnegative(),
});
type UpliftSessionSummaryOut = z.infer<typeof upliftSessionSummary>;

const upliftSessionsResponse = z.object({
  sessions: z.array(upliftSessionSummary),
});
type UpliftSessionsResponseOut = z.infer<typeof upliftSessionsResponse>;

type UpliftGraphRow = typeof schema.upliftGraphs.$inferSelect;

function toUpliftGraphOut(row: UpliftGraphRow): UpliftGraphOut {
  return {
    id: row.id,
    sessionId: row.sessionId,
    taskId: row.taskId,
    phase: row.phase,
    nodes: row.nodes,
    edges: row.edges,
    waves: row.waves,
    recordedBy: row.recordedBy,
    sourceNote: row.sourceNote,
    recordedAt: row.recordedAt.toISOString(),
  };
}

// — CI/CD snapshots (Wave 33) ————————————————————————————————————————————
// GitHub Actions state for a programme's PRs, read host-side by the
// coordinator via the gh API (bounded reads at record time). This Space
// makes NO gh calls, holds no tokens and runs no polling: the coordinator
// records snapshots (appended to ci_snapshots, never replaced) and the
// Space renders them on the linked task and fleet-wide. checksSummary is
// computed by the CALLER from the jobs/checks it read and stored exactly
// as recorded. driverVerdict is recorded only where the coordinator
// supplies one evidenced from the programme's own record (a PR comment /
// gate record) — the Space never computes or invents a verdict.
// recordCiSnapshot appends ONE note entry to the linked task's thread
// only when a taskId is passed AND the snapshot's conclusion changed
// versus the previous snapshot for that repo+PR (a first snapshot for a
// repo+PR never notes) — the change-only rule keeps threads clean.
const ciJob = z.object({
  name: z.string(),
  status: z.string(),
  conclusion: z.string().nullable(),
});

const ciChecksSummary = z.object({
  total: z.number().int().nonnegative(),
  passed: z.number().int().nonnegative(),
  failed: z.number().int().nonnegative(),
  pending: z.number().int().nonnegative(),
});

const ciRunStatus = z.enum(["queued", "in_progress", "completed"]);

const ciSnapshotInput = z.object({
  repo: z
    .string()
    .trim()
    .regex(
      /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/,
      "repo must be in owner/name form (e.g. swcstudiospace/agent-tasks).",
    ),
  prNumber: z.number().int().positive().nullable().optional(),
  runId: z.union([
    z
      .string()
      .trim()
      .min(1, "runId is required — the GitHub Actions run id as read."),
    z.number().int().positive(),
  ]),
  workflowName: z
    .string()
    .trim()
    .min(1, "workflowName is required — the workflow name as read."),
  status: ciRunStatus,
  conclusion: z.string().trim().min(1).nullable().optional(),
  headSha: z.string().trim().default(""),
  jobs: z.array(ciJob).max(2000).default([]),
  checksSummary: ciChecksSummary,
  driverVerdict: z.string().trim().min(1).nullable().optional(),
  driverNote: z.string().nullable().optional(),
  taskId: z.number().int().positive().nullable().optional(),
  recordedBy: z
    .string()
    .trim()
    .min(1, "recordedBy is required — who recorded this snapshot."),
  sourceNote: z.string().default(""),
});

const ciSnapshotOut = z.object({
  id: z.number(),
  repo: z.string(),
  prNumber: z.number().nullable(),
  runId: z.string(),
  workflowName: z.string(),
  status: ciRunStatus,
  conclusion: z.string().nullable(),
  headSha: z.string(),
  jobs: z.array(ciJob),
  checksSummary: ciChecksSummary,
  driverVerdict: z.string().nullable(),
  driverNote: z.string().nullable(),
  taskId: z.number().nullable(),
  recordedBy: z.string(),
  sourceNote: z.string(),
  recordedAt: z.string(),
});
type CiSnapshotOut = z.infer<typeof ciSnapshotOut>;

const ciGroupStatus = z.object({
  repo: z.string(),
  prNumber: z.number().nullable(),
  taskId: z.number().nullable(),
  latest: ciSnapshotOut,
  snapshotCount: z.number().int().nonnegative(),
  ageSeconds: z.number().int().nonnegative(),
});
type CiGroupStatusOut = z.infer<typeof ciGroupStatus>;

const ciStatusResponse = z.object({
  groups: z.array(ciGroupStatus),
});
type CiStatusResponseOut = z.infer<typeof ciStatusResponse>;

type CiSnapshotRow = typeof schema.ciSnapshots.$inferSelect;

function toCiSnapshotOut(row: CiSnapshotRow): CiSnapshotOut {
  return {
    id: row.id,
    repo: row.repo,
    prNumber: row.prNumber,
    runId: row.runId,
    workflowName: row.workflowName,
    status: row.status,
    conclusion: row.conclusion,
    headSha: row.headSha,
    jobs: row.jobs,
    checksSummary: row.checksSummary,
    driverVerdict: row.driverVerdict,
    driverNote: row.driverNote,
    taskId: row.taskId,
    recordedBy: row.recordedBy,
    sourceNote: row.sourceNote,
    recordedAt: row.recordedAt.toISOString(),
  };
}

// — IDE shell (Wave 34) ————————————————————————————————————————————————
// PART A — File Explorer (recorded, read-only). The coordinator browses
// the VPS repo tree over the existing SSH channel and records tree
// snapshots + individual file contents here. This Space's server cannot
// SSH anywhere and reads no filesystem: it only stores and renders what
// was recorded. Tree snapshots are append-only; file contents are one
// row per (rootLabel, path), latest record wins, capped at 100 KB.
// PART B — Terminal (request surface, NO in-Space execution). A command
// request is queued here and executed by a Muse session over the
// existing SSH channel under the normal approval gates. There is no
// execution, no SSH and no shell anywhere in this Space's code.
const REPO_FILE_MAX_BYTES = 100 * 1024;
const TERMINAL_OUTPUT_MAX_CHARS = 20 * 1024;

const repoTreeEntry = z.object({
  path: z.string().trim().min(1, "Every tree entry needs a path."),
  kind: z.enum(["dir", "file"]),
  sizeBytes: z.number().int().nonnegative().optional(),
});

const repoTreeOut = z.object({
  id: z.number(),
  rootLabel: z.string(),
  entries: z.array(repoTreeEntry),
  recordedBy: z.string(),
  sourceNote: z.string(),
  recordedAt: z.string(),
});
type RepoTreeOut = z.infer<typeof repoTreeOut>;

const repoTreeResponse = z.object({
  recorded: z.boolean(),
  tree: repoTreeOut.nullable(),
  ageSeconds: z.number().int().nonnegative().nullable(),
});
type RepoTreeResponseOut = z.infer<typeof repoTreeResponse>;

const repoFileOut = z.object({
  rootLabel: z.string(),
  path: z.string(),
  content: z.string(),
  truncated: z.boolean(),
  recordedBy: z.string(),
  recordedAt: z.string(),
  ageSeconds: z.number().int().nonnegative(),
});

const repoFileResponse = z.discriminatedUnion("recorded", [
  z.object({ recorded: z.literal(true), file: repoFileOut }),
  z.object({ recorded: z.literal(false) }),
]);
type RepoFileResponseOut = z.infer<typeof repoFileResponse>;

const terminalStatus = z.enum(["queued", "done", "error", "refused"]);

const terminalRequestOut = z.object({
  id: z.number(),
  command: z.string(),
  cwd: z.string().nullable(),
  requestedBy: z.string(),
  status: terminalStatus,
  output: z.string().nullable(),
  recordedBy: z.string().nullable(),
  createdAt: z.string(),
  completedAt: z.string().nullable(),
});
type TerminalRequestOut = z.infer<typeof terminalRequestOut>;

type TerminalRequestRow = typeof schema.terminalRequests.$inferSelect;

function toTerminalRequestOut(row: TerminalRequestRow): TerminalRequestOut {
  return {
    id: row.id,
    command: row.command,
    cwd: row.cwd,
    requestedBy: row.requestedBy,
    status: row.status,
    output: row.output,
    recordedBy: row.recordedBy,
    createdAt: row.createdAt.toISOString(),
    completedAt: row.completedAt ? row.completedAt.toISOString() : null,
  };
}

// — Wave 36: Planner, rename, issue trees ————————————————————————————————
// Planner payloads: one action, three moves. resequence carries a
// direction; split carries the new wave's title (+ optional detail);
// owner-switch carries the approval question + options to raise. Every
// field is optional at the schema level and validated per-move in the
// handler so a malformed move fails with a move-specific message.
const plannerPayload = z.object({
  direction: z.enum(["earlier", "later"]).optional(),
  newTitle: z.string().trim().max(200).optional(),
  newDetail: z.string().trim().max(1000).optional(),
  question: z.string().trim().max(500).optional(),
  options: z
    .array(
      z.object({
        label: z.string().trim().min(1).max(200),
        consequence: z.string().trim().max(1000),
      }),
    )
    .max(8)
    .optional(),
  recommendedOption: z.number().int().min(0).optional(),
  context: z.string().trim().max(4000).optional(),
});
type PlannerPayload = z.infer<typeof plannerPayload>;

// Issue trees (Wave 36): recursive node shape, depth-capped by the
// handler's node budget so a pathological payload cannot blow the store.
type IssueTreeNodeInput = {
  key: string;
  title: string;
  url: string;
  notionUrl?: string;
  status?: string;
  children: IssueTreeNodeInput[];
};
const issueTreeNode: z.ZodType<IssueTreeNodeInput> = z.lazy(() =>
  z.object({
    key: z.string().trim().min(1).max(80),
    title: z.string().trim().min(1).max(300),
    url: httpUrl,
    notionUrl: httpUrl.optional(),
    status: z.string().trim().max(80).optional(),
    children: z.array(issueTreeNode).default([]),
  }),
);

// The read-side node shape: identical to the input node except url is
// a plain string — after read-side sanitisation (F-59) it holds either
// an http(s) URL or "" (dropped), which the input schema's httpUrl
// would reject as a response value.
type IssueTreeNodeOut = {
  key: string;
  title: string;
  url: string;
  notionUrl?: string;
  status?: string;
  children: IssueTreeNodeOut[];
};
const issueTreeNodeOut: z.ZodType<IssueTreeNodeOut> = z.lazy(() =>
  z.object({
    key: z.string(),
    title: z.string(),
    url: z.string(),
    notionUrl: z.string().optional(),
    status: z.string().optional(),
    children: z.array(issueTreeNodeOut).default([]),
  }),
);

const issueTreeOut = z.object({
  id: z.number(),
  taskId: z.number(),
  issues: z.array(issueTreeNodeOut),
  recordedBy: z.string(),
  sourceNote: z.string(),
  recordedAt: z.string(),
});
type IssueTreeOut = z.infer<typeof issueTreeOut>;
type IssueTreeRow = typeof schema.issueTrees.$inferSelect;

// Stored issue-tree URLs pass the same read-side http(s) re-check as
// evidence URLs (PR #135 review F-59): a row that predates write-side
// validation, or was restored/hand-edited, must not hand a
// javascript:/data: URL to the renderer. Non-conforming URLs are
// dropped to empty (url) / absent (notionUrl) at this boundary.
function sanitizeIssueTreeNodes(nodes: IssueTreeNodeInput[]): IssueTreeNodeOut[] {
  return nodes.map((node) => ({
    key: node.key,
    title: node.title,
    url: isHttpUrlString(node.url) ? node.url : "",
    notionUrl:
      node.notionUrl !== undefined && node.notionUrl !== null && isHttpUrlString(node.notionUrl)
        ? node.notionUrl
        : undefined,
    status: node.status,
    children: sanitizeIssueTreeNodes(node.children ?? []),
  }));
}

function toIssueTreeOut(row: IssueTreeRow): IssueTreeOut {
  return {
    id: row.id,
    taskId: row.taskId,
    issues: Array.isArray(row.issues)
      ? sanitizeIssueTreeNodes(row.issues as IssueTreeNodeInput[])
      : [],
    recordedBy: row.recordedBy,
    sourceNote: row.sourceNote,
    recordedAt: row.recordedAt.toISOString(),
  };
}

function countIssueNodes(nodes: IssueTreeNodeInput[]): number {
  let n = 0;
  for (const node of nodes) n += 1 + countIssueNodes(node.children ?? []);
  return n;
}

// The recording budget, enforced at the schema boundary (PR #135 review
// F-11): the recursive children shape is bounded in depth and total size
// before the payload is validated, persisted and re-parsed on later
// reads — the handler's own 500-node check then never sees an oversized
// tree. Depth 12 is far beyond any real Linear/Notion hierarchy here.
const ISSUE_TREE_MAX_DEPTH = 12;
const ISSUE_TREE_MAX_NODES = 500;
const issueTreeIssues = z
  .array(issueTreeNode)
  .max(200)
  .superRefine((issues, refineCtx) => {
    let total = 0;
    const walk = (nodes: IssueTreeNodeInput[], depth: number): boolean => {
      if (depth > ISSUE_TREE_MAX_DEPTH) return false;
      for (const node of nodes) {
        total += 1;
        if (total > ISSUE_TREE_MAX_NODES) return false;
        if (!walk(node.children ?? [], depth + 1)) return false;
      }
      return true;
    };
    if (!walk(issues as IssueTreeNodeInput[], 1)) {
      refineCtx.addIssue({
        code: "custom",
        message: `Issue tree exceeds the recording budget (max depth ${ISSUE_TREE_MAX_DEPTH}, max ${ISSUE_TREE_MAX_NODES} issues including children).`,
      });
    }
  });

type EventFieldSpec = { name: string; type: string };
type EventSchemaSpec = {
  version: number;
  fields: EventFieldSpec[];
  producers: string[];
};

// The versioned schema registry (schema v1): for each event type, the
// payload fields with their types and the action(s) that produce it.
// getEventSchema returns this verbatim; the Bus panel renders it.
const EVENT_SCHEMA_REGISTRY: Record<BusEventType, EventSchemaSpec> = {
  "task.created": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "title", type: "string" },
      { name: "waveCount", type: "number" },
    ],
    producers: ["createTask"],
  },
  "task.status_changed": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "fromStatus", type: "string | null" },
      { name: "toStatus", type: "string | null" },
    ],
    producers: ["setTaskStatus"],
  },
  "wave.status_changed": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "waveId", type: "number" },
      { name: "position", type: "number" },
      { name: "fromStatus", type: "string" },
      { name: "toStatus", type: "string" },
    ],
    producers: ["setWaveStatus"],
  },
  "call.started": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "entryId", type: "number" },
      { name: "toolName", type: "string" },
      { name: "summary", type: "string | null" },
    ],
    producers: ["startToolCall", "logToolCall"],
  },
  "call.completed": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "entryId", type: "number" },
      { name: "toolName", type: "string | null" },
      { name: "toolStatus", type: "string" },
      { name: "durationMs", type: "number | null" },
    ],
    producers: ["completeToolCall", "logToolCall"],
  },
  "block.entered": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "source", type: "'task' | 'wave'" },
      { name: "waveId", type: "number | null" },
      { name: "fromStatus", type: "string | null" },
      { name: "toStatus", type: "string" },
    ],
    producers: ["setTaskStatus", "setWaveStatus"],
  },
  "block.cleared": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "source", type: "'task' | 'wave'" },
      { name: "waveId", type: "number | null" },
      { name: "fromStatus", type: "string" },
      { name: "toStatus", type: "string | null" },
    ],
    producers: ["setTaskStatus", "setWaveStatus"],
  },
  "ruling.recorded": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "approvalId", type: "number" },
      { name: "decisionId", type: "number | null" },
      { name: "chosenOption", type: "string" },
      { name: "entryId", type: "number" },
    ],
    producers: ["resolveApproval"],
  },
  "lane_action.dispatched": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "entryId", type: "number" },
      { name: "actionType", type: "string" },
      { name: "effect", type: "string" },
    ],
    producers: ["dispatchLaneAction"],
  },
  "approval.raised": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "approvalId", type: "number" },
      { name: "question", type: "string" },
    ],
    producers: ["raiseApproval"],
  },
  "approval.resolved": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "approvalId", type: "number" },
      { name: "chosenOption", type: "string" },
      { name: "entryId", type: "number" },
    ],
    producers: ["resolveApproval"],
  },
  "evidence.attached": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "evidenceId", type: "number" },
      { name: "entryId", type: "number" },
      { name: "kind", type: "string" },
      { name: "label", type: "string" },
    ],
    producers: ["attachEvidence"],
  },
  "decision.recorded": {
    version: 1,
    fields: [
      { name: "taskId", type: "number | null" },
      { name: "decisionId", type: "number" },
      { name: "ruling", type: "string" },
      { name: "decidedBy", type: "string" },
    ],
    producers: ["recordDecision"],
  },
  // Wave 35 (schema v1 additions): a programme commissioned from inside
  // the Space. The event is the lane assignment / handoff record: the
  // Space cannot spawn agents, so the commission waits on the bus for the
  // main seat to pick it up and create the tracked parent, its wave
  // children and the programme state file. pickupState starts
  // "awaiting-pickup"; nothing about the event claims a dispatch happened.
  "task.commissioned": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "title", type: "string" },
      { name: "prompt", type: "string" },
      { name: "waveCount", type: "number" },
      { name: "handoffEntryId", type: "number" },
      { name: "pickupState", type: "'awaiting-pickup'" },
      { name: "note", type: "string" },
    ],
    producers: ["commissionTask"],
  },
  // Wave 35: the main seat's recorded pickup of a commissioned task —
  // the counterpart that closes the task.commissioned handoff.
  "task.picked_up": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "pickedUpBy", type: "string" },
      { name: "entryId", type: "number" },
      { name: "note", type: "string" },
    ],
    producers: ["recordCommissionPickup"],
  },
  // Wave 35: a code edit recorded by the working session. hasDiff says
  // whether the entry's body carries a unified diff after the summary.
  "edit.recorded": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "entryId", type: "number" },
      { name: "filePath", type: "string" },
      { name: "recordedBy", type: "string" },
      { name: "hasDiff", type: "boolean" },
    ],
    producers: ["recordEditEvent"],
  },
  // Wave 36: a Planner move recorded via recordPlannerAction. The payload
  // names the move so the owning session can mirror it into the
  // programme's state file — the Space itself cannot write host files.
  "planner.action": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "waveId", type: "number" },
      { name: "action", type: "'resequence' | 'split' | 'owner-switch'" },
      { name: "entryId", type: "number" },
      { name: "detail", type: "string" },
    ],
    producers: ["recordPlannerAction"],
  },
  // Wave 36: a task renamed via renameTask.
  "task.renamed": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "oldTitle", type: "string" },
      { name: "newTitle", type: "string" },
      { name: "entryId", type: "number" },
    ],
    producers: ["renameTask"],
  },
  // Wave 26: an owner reply left in a task thread is a first-class bus
  // event the moment it lands — postReply emits it in the same operation
  // as the reply entry is stored, so consumers and the reconcile path see
  // it without polling thread state.
  "owner.reply_received": {
    version: 1,
    fields: [
      { name: "taskId", type: "number" },
      { name: "replyEntryId", type: "number" },
      { name: "excerpt", type: "string" },
    ],
    producers: ["postReply"],
  },
};

const busEventOut = z.object({
  id: z.number(),
  globalSeq: z.number(),
  taskId: z.number().nullable(),
  taskSeq: z.number().nullable(),
  type: busEventType,
  schemaVersion: z.number(),
  payload: z.record(z.string(), z.unknown()),
  createdAt: z.string(),
});
type BusEventOut = z.infer<typeof busEventOut>;

function toBusEventOut(row: BusEventRow): BusEventOut {
  return {
    id: row.id,
    globalSeq: row.globalSeq,
    taskId: row.taskId,
    taskSeq: row.taskSeq,
    type: row.type,
    schemaVersion: row.schemaVersion,
    payload:
      row.payload && typeof row.payload === "object"
        ? (row.payload as Record<string, unknown>)
        : {},
    createdAt: row.createdAt.toISOString(),
  };
}

const deadLetterOut = z.object({
  id: z.number(),
  taskId: z.number().nullable(),
  type: z.string(),
  schemaVersion: z.number(),
  payload: z.record(z.string(), z.unknown()),
  error: z.string(),
  attempts: z.number(),
  createdAt: z.string(),
});
type DeadLetterOut = z.infer<typeof deadLetterOut>;

function toDeadLetterOut(row: DeadLetterRow): DeadLetterOut {
  return {
    id: row.id,
    taskId: row.taskId,
    type: row.type,
    schemaVersion: row.schemaVersion,
    payload:
      row.payload && typeof row.payload === "object"
        ? (row.payload as Record<string, unknown>)
        : {},
    error: row.error,
    attempts: row.attempts,
    createdAt: row.createdAt.toISOString(),
  };
}

// The one place an event is appended to the log. Throws on failure —
// callers that must not fail (emitEvent) catch and dead-letter instead.
async function appendBusEvent(
  ctx: Ctx,
  taskId: number | null,
  type: BusEventType,
  payload: Record<string, unknown>,
): Promise<BusEventRow> {
  const db = ctx.db<typeof schema>();
  // Sequence numbers are computed inside the INSERT statement itself
  // (PR #135 review F-1): a single statement is atomic in SQLite, so two
  // concurrent emissions can never read the same max and both claim it.
  // The unique indexes on global_seq and (task_id, task_seq) are the
  // structural backstop. Under cross-process contention a statement can
  // still lose the race at commit time; the insert is retried a few
  // times before giving up (PR #135 review F-63), so a transient
  // collision no longer dead-letters one event of a related pair while
  // its sibling lands.
  let lastError: unknown = null;
  for (let attempt = 0; attempt < 4; attempt++) {
    try {
      const [row] = await db
        .insert(schema.busEvents)
        .values({
          globalSeq: sql`(SELECT COALESCE(MAX(global_seq), 0) + 1 FROM bus_events)`,
          taskId,
          taskSeq:
            taskId === null
              ? null
              : sql`(SELECT COALESCE(MAX(task_seq), 0) + 1 FROM bus_events WHERE task_id = ${taskId})`,
          type,
          schemaVersion: EVENT_SCHEMA_REGISTRY[type].version,
          payload,
        })
        .returning();
      if (!row) throw new Error("appendBusEvent: insert returned no rows");
      return row;
    } catch (err) {
      lastError = err;
      const message = err instanceof Error ? err.message : String(err);
      // Constraint collisions AND lock contention are transient
      // (PR #135 review F-88): under cross-process load the losing
      // statement more often reports SQLITE_BUSY / "database is
      // locked" than a constraint error, and both deserve the retry.
      if (!/UNIQUE constraint|SQLITE_CONSTRAINT|SQLITE_BUSY|database is locked|database table is locked/i.test(message)) throw err;
      // fall through and retry with a fresh MAX read
    }
  }
  throw lastError instanceof Error ? lastError : new Error("appendBusEvent: insert failed");
}

// Producer entry point. NEVER throws: a failed emission is filed in the
// dead-letter queue with the error and the intended payload, and the
// action that emitted it still succeeds.
async function emitEvent(
  ctx: Ctx,
  taskId: number | null,
  type: BusEventType,
  payload: Record<string, unknown>,
): Promise<void> {
  const db = ctx.db<typeof schema>();
  try {
    await appendBusEvent(ctx, taskId, type, payload);
  } catch (e) {
    try {
      await db.insert(schema.deadLetters).values({
        taskId,
        type,
        schemaVersion: EVENT_SCHEMA_REGISTRY[type].version,
        payload,
        error: e instanceof Error ? e.message : String(e),
        attempts: 1,
      });
    } catch {
      // The DLQ write itself failed — there is nowhere further to file
      // it, and the underlying action must still succeed.
    }
  }
  ctx.invalidateQueries({ queryKeys: [["bus"]] });
}

// — Harness consumers + rules engine (Wave 26) ————————————————————————————
// Consumers are rows in the consumers table plus ONE generic consume
// mechanism (runConsumers below): each enabled consumer reads the events
// after its cursor through the same query readEvents exposes, counts the
// ones its subscription matches, and advances its cursor to the last
// event scanned. Processing never mutates the bus — the only writes are
// the consumer's own cursor/total and, for the rules engine, note entries
// on destination threads.
//
// The three built-ins are seeded rows (seeded: true), inserted once when
// the registry is empty — the same pattern as the Wave 20 templates:
//   health-aggregator — consumes every type; stores nothing beyond its
//     cursor and processed total, which feed the Bus & Health page.
//   audit-chain-feeder — consumes every type; the chain linkage it feeds
//     (bus events per task since that task's chain genesis / head) is
//     computed at read time in getBusHealth. It never touches chained
//     entries: the Wave 4 chain stays entry-based and verifiable exactly
//     as before; the linkage is read-time only.
//   replay-feeder — consumes every type; its cursor is what the health
//     page reports as replay readiness (how much of the bus, from its
//     start point, a W9-style reconstruction could replay).
//
// Rules engine: enabled consumer_rules are evaluated in the same
// runConsumers pass, each against its OWN cursor, so an event fires a
// given rule exactly once across any number of runs and consumers.
// Loop safety: rule notes are appended as plain "note" entries through
// appendEntry — the same append path logUpdate uses — and logUpdate is
// not a bus-emitting action in the Wave 25 wiring (it emits nothing), so
// a rule note produces no bus event and can never trigger another rule.

type ConsumerRow = typeof schema.consumers.$inferSelect;
type ConsumerRuleRow = typeof schema.consumerRules.$inferSelect;

const consumerOut = z.object({
  id: z.number(),
  name: z.string(),
  description: z.string(),
  eventTypes: z.array(z.string()),
  cursor: z.number(),
  processedTotal: z.number(),
  enabled: z.boolean(),
  seeded: z.boolean(),
  lag: z.number(),
  createdAt: z.string(),
  updatedAt: z.string(),
});
type ConsumerOut = z.infer<typeof consumerOut>;

function toConsumerOut(row: ConsumerRow, latestGlobalSeq: number): ConsumerOut {
  return {
    id: row.id,
    name: row.name,
    description: row.description,
    eventTypes: Array.isArray(row.eventTypes) ? row.eventTypes : [],
    cursor: row.cursor,
    processedTotal: row.processedTotal,
    enabled: row.enabled,
    seeded: row.seeded,
    lag: Math.max(0, latestGlobalSeq - row.cursor),
    createdAt: row.createdAt.toISOString(),
    updatedAt: row.updatedAt.toISOString(),
  };
}

const consumerRuleOut = z.object({
  id: z.number(),
  name: z.string(),
  eventTypePattern: z.string(),
  taskIdFilter: z.number().nullable(),
  actionKind: z.literal("thread-note"),
  destinationTaskId: z.number().nullable(),
  destination: z.string(),
  cursor: z.number(),
  enabled: z.boolean(),
  createdAt: z.string(),
});
type ConsumerRuleOut = z.infer<typeof consumerRuleOut>;

function toConsumerRuleOut(row: ConsumerRuleRow): ConsumerRuleOut {
  return {
    id: row.id,
    name: row.name,
    eventTypePattern: row.eventTypePattern,
    taskIdFilter: row.taskIdFilter,
    actionKind: "thread-note",
    destinationTaskId: row.destinationTaskId,
    destination:
      row.destinationTaskId !== null ? `task #${row.destinationTaskId}` : "same-task",
    cursor: row.cursor,
    enabled: row.enabled,
    createdAt: row.createdAt.toISOString(),
  };
}

const SEEDED_CONSUMERS: { name: string; description: string }[] = [
  {
    name: "health-aggregator",
    description:
      "Consumes every bus event. Stores nothing beyond its cursor and processed total — the Bus & Health page recomputes everything else at read time; this consumer's processed counts are its feed.",
  },
  {
    name: "audit-chain-feeder",
    description:
      "Consumes every bus event and feeds the read-time chain linkage on the Bus & Health page: per task, how many bus events post-date that task's Wave 4 chain genesis and chain head. It never rewrites or re-seals the hash chain — the chain stays entry-based and verifiable exactly as before.",
  },
  {
    name: "replay-feeder",
    description:
      "Consumes every bus event. Its cursor is the replay readiness the Bus & Health page reports: how much of the bus, from its start point, a W9-style reconstruction could replay.",
  },
];

// Seeds the three built-in consumers ONCE, the first time the registry is
// read or run while completely empty. A registry with any row (seeded or
// user-registered) is never re-seeded.
async function ensureSeededConsumers(ctx: Ctx): Promise<void> {
  const db = ctx.db<typeof schema>();
  const existing = await db
    .select({ id: schema.consumers.id })
    .from(schema.consumers)
    .limit(1);
  if (existing.length > 0) return;
  const now = new Date();
  for (const c of SEEDED_CONSUMERS) {
    // Conflict-tolerant (PR #135 review F-26): two concurrent first
    // calls can both see the empty registry; the unique name index
    // turns the loser's insert into a no-op instead of failing the
    // whole read/run.
    await db
      .insert(schema.consumers)
      .values({
        name: c.name,
        description: c.description,
        eventTypes: [],
        cursor: 0,
        processedTotal: 0,
        enabled: true,
        seeded: true,
        createdAt: now,
        updatedAt: now,
      })
      .onConflictDoNothing();
  }
}

// A consumer matches an event when its subscription list is empty (every
// type) or names the type (a "*" entry also means every type).
function consumerMatches(consumer: ConsumerRow, type: BusEventType): boolean {
  const types = Array.isArray(consumer.eventTypes) ? consumer.eventTypes : [];
  return types.length === 0 || types.includes("*") || types.includes(type);
}

function ruleMatches(
  rule: ConsumerRuleRow,
  event: BusEventRow,
): boolean {
  if (rule.eventTypePattern !== "*" && rule.eventTypePattern !== event.type) {
    return false;
  }
  if (rule.taskIdFilter !== null && rule.taskIdFilter !== event.taskId) {
    return false;
  }
  return true;
}

// flattenNoteText lives in ./logic (pure, unit-tested): it flattens
// caller-supplied text interpolated into a system-authored note
// (PR #135 review F-85), and its sibling sanitizeStructuredText
// additionally disarms the structured status-entry syntax in free text
// interpolated into status entries (PR #135 follow-up F-110).

// One-line human summary of a bus event for a rule note: the type, the
// owning task, and the payload's identifying fields where present.
function summarizeBusEvent(event: BusEventRow): string {
  const p =
    event.payload && typeof event.payload === "object"
      ? (event.payload as Record<string, unknown>)
      : {};
  const bits: string[] = [event.type];
  if (event.taskId !== null) bits.push(`task #${event.taskId}`);
  const pick = (key: string): string | null => {
    const v = p[key];
    // Payload text is authored on other tasks' threads (PR #135 review
    // F-22): flatten control characters and newlines so a summary can
    // never forge line structure (a fake entry header, a fake system
    // line) wherever it is quoted.
    return typeof v === "string" && v.length > 0
      ? v.replace(/[\u0000-\u001f\u007f]+/g, " ")
      : typeof v === "number"
        ? String(v)
        : null;
  };
  const toolName = pick("toolName");
  if (toolName) bits.push(`tool ${toolName}`);
  const title = pick("title");
  if (title) bits.push(`"${title.slice(0, 80)}"`);
  const question = pick("question");
  if (question) bits.push(`"${question.slice(0, 80)}"`);
  const ruling = pick("ruling");
  if (ruling) bits.push(`"${ruling.slice(0, 80)}"`);
  const toStatus = pick("toStatus");
  if (toStatus) bits.push(`→ ${toStatus}`);
  const excerpt = pick("excerpt");
  if (excerpt) bits.push(`"${excerpt.slice(0, 80)}"`);
  return bits.join(" · ");
}

function ageSeconds(from: Date | null, now: Date): number | null {
  if (from === null) return null;
  return Math.max(0, Math.round((now.getTime() - from.getTime()) / 1000));
}

// The Bus & Health payload (Wave 26). Everything is computed at read time
// from real rows: bus stats use the same reads getBusStats makes, error
// rates reuse computeToolCallStats (the telemetry computation — the same
// error / (ok + error) formula as computeFleetTotals), and the chain
// linkage counts bus events per task against that task's chain genesis
// and head entry times without touching a single chained entry.
const busHealthOut = z.object({
  generatedAt: z.string(),
  bus: z.object({
    totalEvents: z.number(),
    perType: z.array(z.object({ type: busEventType, count: z.number() })),
    latestGlobalSeq: z.number(),
    dlqCount: z.number(),
    busStartSeq: z.number().nullable(),
    busStartedAt: z.string().nullable(),
    ownerRepliesCount: z.number(),
  }),
  consumers: z.array(consumerOut),
  sync: z.object({
    latestEntryAt: z.string().nullable(),
    latestEntryAgeSeconds: z.number().nullable(),
    latestBusEventAt: z.string().nullable(),
    latestBusEventAgeSeconds: z.number().nullable(),
  }),
  hooksEvidencedInSpace: z.object({
    label: z.literal("evidenced in-Space"),
    note: z.string(),
    latestEntryAt: z.string().nullable(),
    latestTrackerSyncAt: z.string().nullable(),
    latestTrackerSyncAgeSeconds: z.number().nullable(),
  }),
  queues: z.object({
    dlqCount: z.number(),
    pendingApprovals: z.number(),
  }),
  errorRates: z.object({
    last24h: z.object({
      calls: z.number(),
      completed: z.number(),
      errors: z.number(),
      errorRate: z.number().nullable(),
    }),
    overall: z.object({
      calls: z.number(),
      completed: z.number(),
      errors: z.number(),
      errorRate: z.number().nullable(),
    }),
  }),
  chainLinkage: z.object({
    note: z.string(),
    tasks: z.array(
      z.object({
        taskId: z.number(),
        title: z.string(),
        chainStarted: z.boolean(),
        busEventsTotal: z.number(),
        busEventsSinceGenesis: z.number().nullable(),
        busEventsSinceHead: z.number().nullable(),
      }),
    ),
  }),
  replay: z.object({
    feederCursor: z.number().nullable(),
    feederLag: z.number().nullable(),
    eventsAvailable: z.number(),
    busStartSeq: z.number().nullable(),
    note: z.string(),
  }),
  rulesNote: z.string(),
});
type BusHealthOut = z.infer<typeof busHealthOut>;

const RULES_LOOP_NOTE =
  "Loop safety: rule notes are appended as plain note entries through the same append path logUpdate uses, and logUpdate is not a bus-emitting action — a rule note produces no bus event, so it can never trigger another rule. Each rule also carries its own cursor, so an event fires a given rule exactly once.";

async function computeBusHealth(ctx: Ctx): Promise<BusHealthOut> {
  const db = ctx.db<typeof schema>();
  const now = new Date();
  await ensureSeededConsumers(ctx);

  // F-69: the bus and entry logs are aggregated in SQL — per-type and
  // per-task COUNTs, first/last bus rows via ORDER BY + LIMIT, and a
  // MAX over thread entries — instead of loading both logs whole and
  // counting in JS on every poll.
  const b = schema.busEvents;
  const [busTotalRow] = await db
    .select({ n: sql<number>`count(*)` })
    .from(b);
  const busTotal = busTotalRow?.n ?? 0;
  const perTypeRows = await db
    .select({ type: b.type, n: sql<number>`count(*)` })
    .from(b)
    .groupBy(b.type);
  const counts = new Map<BusEventType, number>(
    perTypeRows.map((r) => [r.type, r.n]),
  );
  const [firstBus] = await db
    .select()
    .from(b)
    .orderBy(asc(b.globalSeq))
    .limit(1);
  const [lastBus] = await db
    .select()
    .from(b)
    .orderBy(desc(b.globalSeq))
    .limit(1);
  const latestGlobalSeq = lastBus ? lastBus.globalSeq : 0;

  const [dlqCountRow] = await db
    .select({ n: sql<number>`count(*)` })
    .from(schema.deadLetters);
  const dlqCount = dlqCountRow?.n ?? 0;
  const consumerRows = await db
    .select()
    .from(schema.consumers)
    .orderBy(asc(schema.consumers.id));
  const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
  const [pendingApprovalRow] = await db
    .select({ n: sql<number>`count(*)` })
    .from(schema.approvals)
    .where(eq(schema.approvals.status, "pending"));
  const pendingApprovals = pendingApprovalRow?.n ?? 0;

  const [latestEntryRow] = await db
    .select({
      m: sql<number | null>`max(${schema.threadEntries.createdAt})`,
    })
    .from(schema.threadEntries);
  const latestEntry =
    latestEntryRow?.m != null ? new Date(latestEntryRow.m) : null;

  // Latest tracker-sync record across tasks (the reconcile-visible signal
  // stored in-Space): the max checkedAt over tasks carrying a record.
  let latestTrackerSync: Date | null = null;
  for (const t of taskRows) {
    const sync = t.trackerSync;
    if (!sync || typeof sync.checkedAt !== "string") continue;
    const d = new Date(sync.checkedAt);
    if (Number.isNaN(d.getTime())) continue;
    if (latestTrackerSync === null || d.getTime() > latestTrackerSync.getTime()) {
      latestTrackerSync = d;
    }
  }

  // Error rates from the entry log, aggregated in SQL (F-69): counts of
  // tool calls by outcome, overall and for the last 24 hours.
  const dayAgo = new Date(now.getTime() - 24 * 3600 * 1000);
  const callRate = async (since: Date | null) => {
    const te = schema.threadEntries;
    const conditions = [eq(te.kind, "tool_call")];
    if (since) conditions.push(gte(te.createdAt, since));
    const [row] = await db
      .select({
        total: sql<number>`count(*)`,
        ok: sql<number>`coalesce(sum(case when ${te.toolStatus} = 'ok' then 1 else 0 end), 0)`,
        error: sql<number>`coalesce(sum(case when ${te.toolStatus} = 'error' then 1 else 0 end), 0)`,
      })
      .from(te)
      .where(and(...conditions));
    const total = row?.total ?? 0;
    const ok = row?.ok ?? 0;
    const error = row?.error ?? 0;
    const completed = ok + error;
    return {
      calls: total,
      completed,
      errors: error,
      errorRate: completed > 0 ? error / completed : null,
    };
  };
  const rateOverall = await callRate(null);
  const rateLast24h = await callRate(dayAgo);

  // Chain linkage (read-time only): per task, bus events at or after the
  // task's chain genesis entry time, and at or after its chain head entry
  // time. Tasks without a chain report nulls — no genesis exists to count
  // from, and nothing is inferred. Counts are SQL COUNTs (F-69): per-task
  // totals via GROUP BY; the since-genesis / since-head counts come from
  // ONE batched query for the chained tasks' events at or after the
  // earliest threshold, counted per task in JS (Wave 74.1 round 2,
  // F-10 — the previous form ran a separate COUNT per threshold per
  // chained task, 2N queries per poll). Only the genesis/head entry
  // rows themselves are loaded, by id.
  const busCountByTaskRows = await db
    .select({ taskId: b.taskId, n: sql<number>`count(*)` })
    .from(b)
    .where(sql`${b.taskId} is not null`)
    .groupBy(b.taskId);
  const busCountByTask = new Map(
    busCountByTaskRows
      .filter((r) => r.taskId !== null)
      .map((r) => [r.taskId as number, Number(r.n)]),
  );
  const chainEntryIds = [
    ...new Set(
      taskRows.flatMap((t) =>
        [t.chainGenesisEntryId, t.chainHeadEntryId].filter(
          (id): id is number => id !== null,
        ),
      ),
    ),
  ];
  const chainEntryRows =
    chainEntryIds.length > 0
      ? await db
          .select({
            id: schema.threadEntries.id,
            createdAt: schema.threadEntries.createdAt,
          })
          .from(schema.threadEntries)
          .where(inArray(schema.threadEntries.id, chainEntryIds))
      : [];
  const entryTimeById = new Map(chainEntryRows.map((r) => [r.id, r.createdAt]));
  // F-10: one batched query for every chained task's threshold counts.
  // Thresholds differ per task, so a single GROUP BY cannot express
  // them; instead fetch the (taskId, createdAt) pairs for chained
  // tasks at or after the earliest threshold once, and count per task
  // against its own genesis/head instants in JS.
  const thresholds = taskRows.map((t) => ({
    taskId: t.id,
    title: t.title,
    genesis:
      t.chainGenesisEntryId !== null
        ? entryTimeById.get(t.chainGenesisEntryId)
        : undefined,
    head:
      t.chainHeadEntryId !== null
        ? entryTimeById.get(t.chainHeadEntryId)
        : undefined,
  }));
  const chained = thresholds.filter((t) => t.genesis !== undefined || t.head !== undefined);
  let earliestThreshold: Date | null = null;
  for (const t of chained) {
    for (const d of [t.genesis, t.head]) {
      if (d && (earliestThreshold === null || d.getTime() < earliestThreshold.getTime())) {
        earliestThreshold = d;
      }
    }
  }
  const chainedEventRows =
    chained.length > 0 && earliestThreshold !== null
      ? await db
          .select({ taskId: b.taskId, createdAt: b.createdAt })
          .from(b)
          .where(
            and(
              inArray(
                b.taskId,
                chained.map((t) => t.taskId),
              ),
              gte(b.createdAt, earliestThreshold),
            ),
          )
      : [];
  const chainedTimesByTask = new Map<number, number[]>();
  for (const row of chainedEventRows) {
    if (row.taskId === null) continue;
    const list = chainedTimesByTask.get(row.taskId);
    const ms = row.createdAt.getTime();
    if (list) list.push(ms);
    else chainedTimesByTask.set(row.taskId, [ms]);
  }
  const countSince = (taskId: number, since: Date): number => {
    const times = chainedTimesByTask.get(taskId) ?? [];
    const floor = since.getTime();
    let n = 0;
    for (const ms of times) if (ms >= floor) n += 1;
    return n;
  };
  const linkageTasks = thresholds.map((t) => {
    return {
      taskId: t.taskId,
      title: t.title,
      chainStarted: t.genesis !== undefined,
      busEventsTotal: busCountByTask.get(t.taskId) ?? 0,
      busEventsSinceGenesis: t.genesis ? countSince(t.taskId, t.genesis) : null,
      busEventsSinceHead: t.head ? countSince(t.taskId, t.head) : null,
    };
  });

  const replayFeeder = consumerRows.find((c) => c.name === "replay-feeder") ?? null;

  return {
    generatedAt: now.toISOString(),
    bus: {
      totalEvents: busTotal,
      perType: schema.BUS_EVENT_TYPES.map((type) => ({
        type,
        count: counts.get(type) ?? 0,
      })).filter((p) => p.count > 0),
      latestGlobalSeq,
      dlqCount,
      busStartSeq: firstBus ? firstBus.globalSeq : null,
      busStartedAt: firstBus ? firstBus.createdAt.toISOString() : null,
      ownerRepliesCount: counts.get("owner.reply_received") ?? 0,
    },
    consumers: consumerRows.map((c) => toConsumerOut(c, latestGlobalSeq)),
    sync: {
      latestEntryAt: latestEntry ? latestEntry.toISOString() : null,
      latestEntryAgeSeconds: ageSeconds(latestEntry, now),
      latestBusEventAt: lastBus ? lastBus.createdAt.toISOString() : null,
      latestBusEventAgeSeconds: ageSeconds(lastBus ? lastBus.createdAt : null, now),
    },
    hooksEvidencedInSpace: {
      label: "evidenced in-Space",
      note: "The Space cannot read the host's hook files, so this section shows only what is evidenced in-Space: the most recent thread entry time and the most recent tracker-sync record time — the signals the reconcile path itself can see. Host hook state is not claimed here.",
      latestEntryAt: latestEntry ? latestEntry.toISOString() : null,
      latestTrackerSyncAt: latestTrackerSync ? latestTrackerSync.toISOString() : null,
      latestTrackerSyncAgeSeconds: ageSeconds(latestTrackerSync, now),
    },
    queues: {
      dlqCount,
      pendingApprovals,
    },
    errorRates: {
      last24h: rateLast24h,
      overall: rateOverall,
    },
    chainLinkage: {
      note: "Read-time linkage only: the Wave 4 hash chain stays entry-based and is never rewritten or re-sealed by the bus. Counts are bus events whose time is at or after the task's chain genesis (or current head) entry time, so the W9 replay and the chain can be read together.",
      tasks: linkageTasks,
    },
    replay: {
      feederCursor: replayFeeder ? replayFeeder.cursor : null,
      feederLag: replayFeeder ? Math.max(0, latestGlobalSeq - replayFeeder.cursor) : null,
      eventsAvailable: busTotal,
      busStartSeq: firstBus ? firstBus.globalSeq : null,
      note: "Replay readiness: a W9-style reconstruction can replay every event on the bus from its start point; the replay-feeder's cursor shows how far that replay has been consumed, and its lag is what remains.",
    },
    rulesNote: RULES_LOOP_NOTE,
  };
}

// — Tamper-evident audit chain (Wave 4) ————————————————————————————————————
// Each task may carry a hash chain over its thread entries. initChain
// appends a chain_genesis entry whose prevHash is a checkpoint digest over
// all pre-existing (pre-chain) entries; every entry created afterwards is
// chained at creation. Pre-chain entries keep null hashes forever — history
// is never rewritten or backfilled.
//
// Canonical encodings (unit separator \u001f between fields, record
// separator \u001e between checkpoint records; createdAt as epoch ms):
//   checkpoint = SHA-256 over pre-genesis entries in id order, each encoded
//     id ␟ kind ␟ author ␟ createdAtMs ␟ body, records joined by ␞
//   entryHash  = SHA-256(prevHash ␟ id ␟ kind ␟ author ␟ createdAtMs ␟
//     body ␟ toolName ␟ toolStatus)   (null fields encode as "")
//
// Chain head tracking: the task row stores chainHeadHash /
// chainHeadEntryId / chainGenesisEntryId / chainCheckpoint. appendEntry
// reads the head from the task row, inserts the entry, computes its hash
// from the stored row (id and createdAt are database-assigned, so the hash
// can only be computed after the insert), then writes the entry's hashes
// and the new head onto the task row in ONE batch. verifyChain compares
// the stored head against the actual last chained entry and reports a
// mismatch rather than trusting it.
//
// Concurrency: all chain mutations for a task (appendEntry, initChain,
// resealFromEntry) run under a per-task in-process mutex (withChainLock),
// so simultaneous action invocations against this server cannot read the
// same head and fork the chain. The mutex is process-local: it serialises
// writers going through this artifact's server, which is the only writer
// of these tables. If the stored head ever did disagree with the walked
// chain (e.g. a hand-edited database), verifyChain surfaces it as a
// head-mismatch rather than papering over it.

const chainLocks = new Map<number, Promise<void>>();

async function withChainLock<T>(taskId: number, fn: () => Promise<T>): Promise<T> {
  const prev = chainLocks.get(taskId) ?? Promise.resolve();
  let release: () => void = () => {};
  const gate = new Promise<void>((resolve) => {
    release = resolve;
  });
  const tail = prev.then(() => gate);
  chainLocks.set(taskId, tail);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (chainLocks.get(taskId) === tail) chainLocks.delete(taskId);
  }
}

const FIELD_SEP = "\u001f";
const RECORD_SEP = "\u001e";

async function sha256Hex(input: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(input),
  );
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function hashField(value: string | number | null | undefined): string {
  return value === null || value === undefined ? "" : String(value);
}

function computeEntryHash(entry: {
  prevHash: string;
  id: number;
  kind: string;
  author: string;
  createdAt: Date;
  body: string;
  toolName: string | null;
  toolStatus: string | null;
}): Promise<string> {
  return sha256Hex(
    [
      entry.prevHash,
      entry.id,
      entry.kind,
      entry.author,
      entry.createdAt.getTime(),
      entry.body,
      hashField(entry.toolName),
      hashField(entry.toolStatus),
    ]
      .map(hashField)
      .join(FIELD_SEP),
  );
}

function computeCheckpoint(preEntries: EntryRow[]): Promise<string> {
  return sha256Hex(
    preEntries
      .map((e) =>
        [e.id, e.kind, e.author, e.createdAt.getTime(), e.body]
          .map(hashField)
          .join(FIELD_SEP),
      )
      .join(RECORD_SEP),
  );
}

const chainState = z.object({
  started: z.boolean(),
  genesisEntryId: z.number().nullable(),
  checkpoint: z.string().nullable(),
  headHash: z.string().nullable(),
  headEntryId: z.number().nullable(),
  chainedCount: z.number(),
});
type ChainState = z.infer<typeof chainState>;

function chainStateOf(task: TaskRow, entryRows: EntryRow[]): ChainState {
  return {
    started: task.chainGenesisEntryId !== null,
    genesisEntryId: task.chainGenesisEntryId,
    checkpoint: task.chainCheckpoint,
    headHash: task.chainHeadHash,
    headEntryId: task.chainHeadEntryId,
    chainedCount: entryRows.filter((e) => e.entryHash !== null).length,
  };
}

const verifyResult = z.object({
  ok: z.boolean(),
  reason: z.string().nullable(),
  entriesChecked: z.number(),
  genesisEntryId: z.number().nullable(),
  firstMismatchEntryId: z.number().nullable(),
  headHash: z.string().nullable(),
});
type VerifyResult = z.infer<typeof verifyResult>;

// Recomputes the whole chain for a task from its stored rows. Pure read:
// never creates or repairs anything.
async function computeVerification(
  task: TaskRow,
  entryRows: EntryRow[],
): Promise<VerifyResult> {
  const genesis =
    task.chainGenesisEntryId !== null
      ? entryRows.find((e) => e.id === task.chainGenesisEntryId)
      : entryRows.find((e) => e.kind === "chain_genesis");
  if (!genesis || genesis.entryHash === null || genesis.prevHash === null) {
    return {
      ok: false,
      reason: "no-chain",
      entriesChecked: 0,
      genesisEntryId: null,
      firstMismatchEntryId: null,
      headHash: task.chainHeadHash,
    };
  }
  const fail = (
    reason: string,
    firstMismatchEntryId: number,
    entriesChecked: number,
    headHash: string | null,
  ): VerifyResult => ({
    ok: false,
    reason,
    entriesChecked,
    genesisEntryId: genesis.id,
    firstMismatchEntryId,
    headHash,
  });

  // The stored head pointers must agree with the genesis entry itself.
  if (task.chainGenesisEntryId !== genesis.id || task.chainCheckpoint !== genesis.prevHash) {
    return fail("head-mismatch", genesis.id, 0, task.chainHeadHash);
  }
  // Re-derive the checkpoint from the pre-genesis entries (everything with
  // a smaller id). Any pre-genesis entry carrying hashes is itself a break.
  const preEntries = entryRows.filter((e) => e.id < genesis.id);
  if (preEntries.some((e) => e.entryHash !== null || e.prevHash !== null)) {
    const bad = preEntries.find((e) => e.entryHash !== null || e.prevHash !== null);
    return fail("pre-chain-entry-hashed", bad?.id ?? genesis.id, 0, task.chainHeadHash);
  }
  if ((await computeCheckpoint(preEntries)) !== genesis.prevHash) {
    return fail("checkpoint-mismatch", genesis.id, 0, task.chainHeadHash);
  }
  // Walk the chained entries in id order, checking linkage and content.
  const chained = entryRows.filter((e) => e.id >= genesis.id);
  let expectedPrev = genesis.prevHash;
  let checked = 0;
  for (const entry of chained) {
    if (entry.prevHash === null || entry.entryHash === null) {
      return fail("unchained-entry", entry.id, checked, task.chainHeadHash);
    }
    if (entry.prevHash !== expectedPrev) {
      return fail("prev-hash-mismatch", entry.id, checked, task.chainHeadHash);
    }
    const recomputed = await computeEntryHash({ ...entry, prevHash: entry.prevHash });
    if (recomputed !== entry.entryHash) {
      return fail("entry-hash-mismatch", entry.id, checked, task.chainHeadHash);
    }
    expectedPrev = entry.entryHash;
    checked += 1;
  }
  const lastChained = chained[chained.length - 1];
  const walkedHead = lastChained?.entryHash ?? null;
  // The stored head must match the actual last chained entry — a forked or
  // truncated chain surfaces here instead of being papered over.
  if (
    task.chainHeadHash !== walkedHead ||
    (lastChained !== undefined && task.chainHeadEntryId !== lastChained.id)
  ) {
    return fail("head-mismatch", lastChained?.id ?? genesis.id, checked, walkedHead);
  }
  return {
    ok: true,
    reason: null,
    entriesChecked: checked,
    genesisEntryId: genesis.id,
    firstMismatchEntryId: null,
    headHash: walkedHead,
  };
}

// Re-seals one already-chained entry after a legitimate in-place update
// (the tool-call completion paths rewrite body / toolName / toolStatus,
// which are hash inputs). The entry keeps its prevHash; its entryHash is
// recomputed, and every later chained entry is re-linked in id order, so
// the chain stays internally consistent with the completion recorded. The
// task row's stored head is updated in the same batch. Entries whose
// content never changes are never touched by this.
async function resealFromEntry(ctx: Ctx, taskId: number, entryId: number) {
  return withChainLock(taskId, () => resealFromEntryLocked(ctx, taskId, entryId));
}

async function resealFromEntryLocked(ctx: Ctx, taskId: number, entryId: number) {
  const db = ctx.db<typeof schema>();
  const [task] = await db.select().from(schema.tasks).where(eq(schema.tasks.id, taskId));
  if (!task || task.chainGenesisEntryId === null) return;
  const rows = await db
    .select()
    .from(schema.threadEntries)
    .where(eq(schema.threadEntries.taskId, taskId))
    .orderBy(asc(schema.threadEntries.id));
  const startIdx = rows.findIndex((e) => e.id === entryId);
  if (startIdx < 0) return;
  const start = rows[startIdx];
  if (!start) return;
  // Two cases: a chained entry was rewritten (re-seal from it onward),
  // or a PRE-chain entry was rewritten — the completion paths can update
  // a tool call that was already running when initChain checkpointed it
  // (PR #135 review F-24). A pre-chain entry carries no hashes, but its
  // body feeds the genesis checkpoint, so the checkpoint is recomputed
  // over the current pre-genesis entries and the whole chain is
  // re-sealed from the genesis entry; otherwise verifyChain reports a
  // permanent checkpoint-mismatch for a legitimate completion.
  let sealFromIdx = startIdx;
  let initialPrev: string | null = start.prevHash;
  let newCheckpoint: string | null = null;
  if (start.entryHash === null || start.prevHash === null) {
    const genesisId = task.chainGenesisEntryId;
    if (genesisId === null || start.id >= genesisId) return;
    const genesisIdx = rows.findIndex((e) => e.id === genesisId);
    if (genesisIdx < 0) return;
    newCheckpoint = await computeCheckpoint(rows.filter((e) => e.id < genesisId));
    sealFromIdx = genesisIdx;
    initialPrev = newCheckpoint;
  }
  if (initialPrev === null) return;
  const statements: BatchItem<"sqlite">[] = [];
  let prevHash = initialPrev;
  let headHash = task.chainHeadHash;
  let headEntryId = task.chainHeadEntryId;
  for (let i = sealFromIdx; i < rows.length; i++) {
    const row = rows[i];
    if (!row || row.entryHash === null) continue;
    const entryHash = await computeEntryHash({ ...row, prevHash });
    statements.push(
      db
        .update(schema.threadEntries)
        .set({ prevHash, entryHash })
        .where(eq(schema.threadEntries.id, row.id)),
    );
    prevHash = entryHash;
    headHash = entryHash;
    headEntryId = row.id;
  }
  statements.push(
    db
      .update(schema.tasks)
      .set({
        chainHeadHash: headHash,
        chainHeadEntryId: headEntryId,
        ...(newCheckpoint !== null ? { chainCheckpoint: newCheckpoint } : {}),
        updatedAt: new Date(),
      })
      .where(eq(schema.tasks.id, taskId)),
  );
  const [first, ...rest] = statements;
  if (first) await db.batch([first, ...rest]);
}

// Owner authority (PR #135 review F-33/F-34/F-35): the platform
// verifies the caller on every invocation and exposes it as
// ctx.viewer. Default-deny (see ownerOnlyByDefault): every action
// outside PEER_READABLE requires an owner principal: the owner's own
// session, or the owner's Muse acting by native delegation
// (viewer.delegate "agent"/"schedule"). Peers (isOwner is always
// false for them) and unverified callers are refused. The returned
// label records HOW the owner acted, so stored attributions (decision
// log decidedBy, terminal requestedBy) stay truthful about it.
function requireOwnerPrincipal(
  ctx: Ctx,
  action: string,
): { label: string; delegated: boolean } {
  const viewer = ctx.viewer;
  if (!viewer || viewer.isOwner !== true) {
    throw new Error(
      `${action} requires the owner — this caller is not verified as the Space owner, so the action was refused.`,
    );
  }
  // Delegation is read off the principal itself, whatever its source
  // (PR #135 review F-64): a delegated call is labelled delegated even
  // if a future platform source other than "local" grows the field —
  // the plain "Ove" label is reserved for the owner's own session.
  const delegate = (viewer as { delegate?: unknown }).delegate;
  if (delegate === "agent" || delegate === "schedule") {
    return {
      label: delegate === "schedule" ? "Ove (via Muse schedule)" : "Ove (via Muse delegation)",
      delegated: true,
    };
  }
  return { label: "Ove", delegated: false };
}

// Existence gate for task-scoped writes (PR #135 review F-4): actions
// that create rows under a taskId must refuse a task that does not exist,
// so a stale or deleted id can never mint orphan entries, waves or
// updates that corrupt counts, feeds and the audit chain's own checks.
async function assertTaskExists(ctx: Ctx, taskId: number): Promise<void> {
  const db = ctx.db<typeof schema>();
  const [task] = await db
    .select({ id: schema.tasks.id })
    .from(schema.tasks)
    .where(eq(schema.tasks.id, taskId));
  if (!task) throw new Error("That task no longer exists.");
}

async function appendEntry(
  ctx: Ctx,
  values: typeof schema.threadEntries.$inferInsert,
): Promise<number> {
  return withChainLock(values.taskId, () => appendEntryLocked(ctx, values));
}

async function appendEntryLocked(
  ctx: Ctx,
  values: typeof schema.threadEntries.$inferInsert,
): Promise<number> {
  const db = ctx.db<typeof schema>();
  const [task] = await db
    .select()
    .from(schema.tasks)
    .where(eq(schema.tasks.id, values.taskId));
  const chainActive =
    task !== undefined && task.chainGenesisEntryId !== null && task.chainHeadHash !== null;
  const [entry] = await db.insert(schema.threadEntries).values(values).returning();
  if (!entry) throw new Error("appendEntry: insert returned no rows");
  if (!chainActive || !task) {
    await touchTask(ctx, values.taskId);
    return entry.id;
  }
  // Chain the new entry onto the stored head, then advance the head — the
  // hash stamp and the head update land in one batch.
  const prevHash = task.chainHeadHash as string;
  const entryHash = await computeEntryHash({ ...entry, prevHash });
  await db.batch([
    db
      .update(schema.threadEntries)
      .set({ prevHash, entryHash })
      .where(eq(schema.threadEntries.id, entry.id)),
    // The head advance is conditional on the head still being the one
    // this entry chained onto (PR #135 review F-62): the process-local
    // chain lock cannot span processes, so a concurrent writer in
    // another process turns this update into a no-op instead of a
    // fork — and the verification below then repairs the chain.
    db
      .update(schema.tasks)
      .set({ chainHeadHash: entryHash, chainHeadEntryId: entry.id, updatedAt: new Date() })
      .where(
        and(eq(schema.tasks.id, values.taskId), eq(schema.tasks.chainHeadHash, prevHash)),
      ),
  ]);
  // Verify the head actually advanced to this entry. If another
  // process won the race, re-seal the whole chain from genesis in id
  // order (deterministic repair) and verify once more; a chain that
  // still does not head at this entry fails loudly rather than
  // silently forking.
  const [after] = await db
    .select()
    .from(schema.tasks)
    .where(eq(schema.tasks.id, values.taskId));
  if (after && after.chainHeadEntryId !== entry.id) {
    await resealFromEntryLocked(ctx, values.taskId, after.chainGenesisEntryId ?? entry.id);
    const [repaired] = await db
      .select()
      .from(schema.tasks)
      .where(eq(schema.tasks.id, values.taskId));
    if (repaired && repaired.chainHeadEntryId !== entry.id) {
      // Another writer may have legitimately chained AFTER this entry
      // (its entry is a descendant); accept only if this entry is in
      // the walked chain — computeVerification decides.
      const rowsNow = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, values.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const verification = await computeVerification(repaired, rowsNow);
      if (!verification.ok) {
        throw new Error(
          "appendEntry: the audit chain head could not be advanced consistently (concurrent writers) — the append was not chained. Retry the action.",
        );
      }
    }
  }
  return entry.id;
}

// The id the next thread entry will take (AUTOINCREMENT never reuses one).
const nextEntryId = sql<number>`(coalesce((select seq from sqlite_sequence where name = 'thread_entries'), 0) + 1)`;

// Writes one consumer-rule note, chains it onto the task's audit chain when
// one is active, and moves the rule's cursor to its event, all in one batch
// (one transaction): everything lands or nothing does. The id is chosen up
// front because the entry hash covers it. Returns null, with nothing written,
// when the cursor is no longer `from` (another run owns it) or the task is gone.
async function appendRuleNote(
  ctx: Ctx,
  ruleId: number,
  from: number,
  to: number,
  values: typeof schema.threadEntries.$inferInsert,
): Promise<number | null> {
  return withChainLock(values.taskId, async () => {
    const db = ctx.db<typeof schema>();
    const atCursor = and(eq(schema.consumerRules.id, ruleId), eq(schema.consumerRules.cursor, from));
    // A writer outside this task's lock can take the id or move the chain head
    // first; the batch then writes nothing and both are read again.
    for (let attempt = 0; attempt < 5; attempt++) {
      const [next] = await db
        .select({ id: nextEntryId })
        .from(schema.consumerRules)
        .where(atCursor);
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, values.taskId));
      if (!next || !task) return null;
      const prevHash = task.chainGenesisEntryId === null ? null : task.chainHeadHash;
      const createdAt = new Date();
      const entryHash =
        prevHash === null
          ? null
          : await computeEntryHash({
              prevHash,
              id: next.id,
              kind: values.kind,
              author: values.author,
              createdAt,
              body: values.body,
              toolName: values.toolName ?? null,
              toolStatus: values.toolStatus ?? null,
            });
      // INSERT … SELECT names every column and applies no schema defaults.
      const row: Record<string, unknown> = {
        ...values,
        id: next.id,
        createdAt,
        prevHash: entryHash === null ? null : prevHash,
        entryHash,
      };
      const fields = Object.entries(getTableColumns(schema.threadEntries)).map(([key, column]) =>
        sql`${sql.param(row[key] ?? null, column)}`,
      );
      const headUnmoved = sql`exists (select 1 from ${schema.tasks} where ${schema.tasks.id} = ${values.taskId} and ${schema.tasks.chainHeadHash} is ${task.chainHeadHash})`;
      // True only when this batch's insert landed.
      const written = sql`exists (select 1 from ${schema.threadEntries} where ${and(
        eq(schema.threadEntries.id, next.id),
        eq(schema.threadEntries.taskId, values.taskId),
        eq(schema.threadEntries.createdAt, createdAt),
        eq(schema.threadEntries.body, values.body),
      )})`;
      const [[entry]] = await db.batch([
        db
          .insert(schema.threadEntries)
          .select(
            sql`select ${sql.join(fields, sql`, `)} from ${schema.consumerRules} where ${and(atCursor, eq(nextEntryId, next.id), headUnmoved)}`,
          )
          .returning(),
        db
          .update(schema.tasks)
          .set({
            updatedAt: createdAt,
            ...(entryHash === null ? {} : { chainHeadHash: entryHash, chainHeadEntryId: next.id }),
          })
          .where(and(eq(schema.tasks.id, values.taskId), written)),
        db.update(schema.consumerRules).set({ cursor: to }).where(and(atCursor, written)),
      ]);
      if (entry) return entry.id;
    }
    throw new Error(
      `runConsumers: task #${values.taskId} kept changing while a rule note was written — nothing was written for this event. Retry the action.`,
    );
  });
}

// — Telemetry (Wave 6) ————————————————————————————————————————————————————
// Computed at read time from thread entries and waves; nothing is stored
// and no entries are created. gateScore and tokenSpend have no structured
// source in the data, so they are always null — never parsed from prose
// and never estimated.

const toolCallStats = z.object({
  total: z.number(),
  ok: z.number(),
  error: z.number(),
  running: z.number(),
  totalDurationMs: z.number(),
  avgDurationMs: z.number().nullable(),
  maxDurationMs: z.number().nullable(),
});
type ToolCallStats = z.infer<typeof toolCallStats>;

const taskTelemetry = z.object({
  taskId: z.number(),
  title: z.string(),
  entriesTotal: z.number(),
  updatesCount: z.number(),
  repliesCount: z.number(),
  statusChangesCount: z.number(),
  toolCalls: toolCallStats,
  errorRate: z.number().nullable(),
  waves: z.object({ done: z.number(), total: z.number() }),
  firstActivityAt: z.string().nullable(),
  lastActivityAt: z.string().nullable(),
  activeSpanHours: z.number(),
  gateScore: z.null(),
  tokenSpend: z.null(),
});
type TaskTelemetry = z.infer<typeof taskTelemetry>;

const fleetTotals = z.object({
  taskCount: z.number(),
  entriesTotal: z.number(),
  updatesCount: z.number(),
  repliesCount: z.number(),
  statusChangesCount: z.number(),
  toolCalls: toolCallStats,
  errorRate: z.number().nullable(),
  waves: z.object({ done: z.number(), total: z.number() }),
});
type FleetTotals = z.infer<typeof fleetTotals>;

function computeToolCallStats(entryRows: EntryRow[]): ToolCallStats {
  const calls = entryRows.filter((e) => e.kind === "tool_call");
  const ok = calls.filter((e) => e.toolStatus === "ok").length;
  const error = calls.filter((e) => e.toolStatus === "error").length;
  const running = calls.filter((e) => e.toolStatus === "running").length;
  // Durations of 0 are "no duration recorded" (legacy one-shot rows,
  // PR #135 review F-40) and stay out of the averages, as in
  // computeAnomalies.
  const durations = calls
    .map((e) => e.durationMs)
    .filter((d): d is number => d !== null && d !== undefined && d > 0);
  const totalDurationMs = durations.reduce((sum, d) => sum + d, 0);
  return {
    total: calls.length,
    ok,
    error,
    running,
    totalDurationMs,
    avgDurationMs:
      durations.length > 0 ? Math.round(totalDurationMs / durations.length) : null,
    maxDurationMs: durations.length > 0 ? Math.max(...durations) : null,
  };
}

function computeTaskTelemetry(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
): TaskTelemetry {
  const toolCalls = computeToolCallStats(entryRows);
  const completed = toolCalls.ok + toolCalls.error;
  const errorRate = completed > 0 ? toolCalls.error / completed : null;

  let firstActivityAt: string | null = null;
  let lastActivityAt: string | null = null;
  let activeSpanHours = 0;
  if (entryRows.length > 0) {
    let firstMs = Number.POSITIVE_INFINITY;
    let lastMs = Number.NEGATIVE_INFINITY;
    for (const e of entryRows) {
      const created = e.createdAt.getTime();
      if (created < firstMs) firstMs = created;
      if (created > lastMs) lastMs = created;
      if (e.completedAt) {
        const c = e.completedAt.getTime();
        if (c > lastMs) lastMs = c;
      }
      if (e.heartbeatAt) {
        const h = e.heartbeatAt.getTime();
        if (h > lastMs) lastMs = h;
      }
    }
    if (Number.isFinite(firstMs) && Number.isFinite(lastMs)) {
      firstActivityAt = new Date(firstMs).toISOString();
      lastActivityAt = new Date(lastMs).toISOString();
      activeSpanHours = Math.round(((lastMs - firstMs) / 3600000) * 10) / 10;
    }
  }

  return {
    taskId: task.id,
    title: task.title,
    entriesTotal: entryRows.length,
    updatesCount: entryRows.filter((e) => e.kind === "update").length,
    repliesCount: entryRows.filter((e) => e.kind === "reply").length,
    statusChangesCount: entryRows.filter((e) => e.kind === "status").length,
    toolCalls,
    errorRate,
    waves: {
      done: waveRows.filter((w) => w.status === "done").length,
      total: waveRows.length,
    },
    firstActivityAt,
    lastActivityAt,
    activeSpanHours,
    gateScore: null,
    tokenSpend: null,
  };
}

function computeFleetTotals(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
): FleetTotals {
  const toolCalls = computeToolCallStats(entryRows);
  const completed = toolCalls.ok + toolCalls.error;
  return {
    taskCount: taskRows.length,
    entriesTotal: entryRows.length,
    updatesCount: entryRows.filter((e) => e.kind === "update").length,
    repliesCount: entryRows.filter((e) => e.kind === "reply").length,
    statusChangesCount: entryRows.filter((e) => e.kind === "status").length,
    toolCalls,
    errorRate: completed > 0 ? toolCalls.error / completed : null,
    waves: {
      done: waveRows.filter((w) => w.status === "done").length,
      total: waveRows.length,
    },
  };
}

const telemetryResponse = z.object({
  task: taskTelemetry.nullable(),
  fleet: z
    .object({
      tasks: z.array(taskTelemetry),
      totals: fleetTotals,
    })
    .nullable(),
});
type TelemetryResponse = z.infer<typeof telemetryResponse>;

// — Fleet health + global search (Wave 7) ————————————————————————————————
// Fleet health is computed at read time from the same primitives the rest
// of the Space uses (derived status, liveness, Wave 6 tool-call stats and
// the tracker verdict). Nothing is stored. The formula is transparent and
// returned in full as healthBreakdown:
//   start at 100; a done task is always 100. Otherwise:
//     −40 if status is blocked
//     −25 if liveness is stalled, −10 if feed-dark (running tasks only —
//         liveness is "n/a" for every other status, so this never fires
//         for them)
//     −20 × tool-call errorRate (0 when there are no completed calls)
//     −10 if trackerSync verdict is conflict
//   Clamp to 0–100 and round to an integer.

const healthBreakdown = z.object({
  base: z.number(),
  blockedPenalty: z.number(),
  livenessPenalty: z.number(),
  livenessState: livenessState,
  errorRate: z.number().nullable(),
  errorRatePenalty: z.number(),
  trackerPenalty: z.number(),
  trackerVerdict: z.string().nullable(),
  totalPenalty: z.number(),
});
type HealthBreakdown = z.infer<typeof healthBreakdown>;

const fleetHealthRow = z.object({
  taskId: z.number(),
  title: z.string(),
  status: taskStatus,
  wavesDone: z.number(),
  wavesTotal: z.number(),
  healthScore: z.number(),
  healthBreakdown,
  blockAgeMinutes: z.number().nullable(),
  blockAgeBasis: z.enum(["status-entry", "last-activity"]).nullable(),
  waveVelocityPerDay: z.number(),
  etaDays: z.number().nullable(),
  lastActivityAt: z.string(),
  createdAt: z.string(),
});
type FleetHealthRow = z.infer<typeof fleetHealthRow>;

function computeFleetHealthRow(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date = new Date(),
): FleetHealthRow {
  const d = deriveStatus(task, waveRows);
  const lastActivity = computeLastActivity(task, entryRows);
  const current = computeCurrentActivity(entryRows);
  const stats = computeToolCallStats(entryRows);
  return buildFleetHealthRow(task, d, lastActivity, current, stats, entryRows, now);
}

// The health-row computation shared by the row-based path above and
// the SQL-aggregate fleet path (PR #135 follow-up F-69): everything the
// computation needs arrives as arguments — derived status, last
// activity, current activity, tool-call stats, and the task's status
// entries (the only entries block-age derivation reads) — so the fleet
// poll never has to load whole threads to produce the same row.
function buildFleetHealthRow(
  task: TaskRow,
  d: ReturnType<typeof deriveStatus>,
  lastActivity: Date,
  current: z.infer<typeof currentActivity>,
  stats: ToolCallStats,
  entryRows: EntryRow[],
  now: Date = new Date(),
): FleetHealthRow {
  const live = computeLiveness(task, d.status, lastActivity, current, now);
  const completed = stats.ok + stats.error;
  const errorRate = completed > 0 ? stats.error / completed : null;
  const tracker = normalizeTrackerSync(task.trackerSync);
  const trackerVerdict = tracker?.verdict ?? null;

  let breakdown: HealthBreakdown;
  let healthScore: number;
  if (d.status === "done") {
    breakdown = {
      base: 100,
      blockedPenalty: 0,
      livenessPenalty: 0,
      livenessState: live.state,
      errorRate,
      errorRatePenalty: 0,
      trackerPenalty: 0,
      trackerVerdict,
      totalPenalty: 0,
    };
    healthScore = 100;
  } else {
    const blockedPenalty = d.status === "blocked" ? 40 : 0;
    const livenessPenalty =
      d.status === "running"
        ? live.state === "stalled"
          ? 25
          : live.state === "feed-dark"
            ? 10
            : 0
        : 0;
    const errorRatePenalty =
      errorRate !== null ? Math.round(20 * errorRate * 100) / 100 : 0;
    const trackerPenalty = trackerVerdict === "conflict" ? 10 : 0;
    const totalPenalty =
      Math.round(
        (blockedPenalty + livenessPenalty + errorRatePenalty + trackerPenalty) * 100,
      ) / 100;
    const raw = 100 - totalPenalty;
    healthScore = Math.max(0, Math.min(100, Math.round(raw)));
    breakdown = {
      base: 100,
      blockedPenalty,
      livenessPenalty,
      livenessState: live.state,
      errorRate,
      errorRatePenalty,
      trackerPenalty,
      trackerVerdict,
      totalPenalty,
    };
  }

  // Block age: minutes since the task most recently entered blocked.
  // Preferred source is the latest status entry whose body records a move
  // into blocked (setTaskStatus writes "Task status set to BLOCKED";
  // setWaveStatus writes "… → blocked"). Fall back to lastActivityAt.
  let blockAgeMinutes: number | null = null;
  let blockAgeBasis: "status-entry" | "last-activity" | null = null;
  if (d.status === "blocked") {
    const blockedEntries = entryRows
      .filter((e) => e.kind === "status")
      .filter((e) => recordsMoveIntoBlocked(e.body))
      .sort((a, b) => b.id - a.id);
    const latestBlocked = blockedEntries[0];
    if (latestBlocked) {
      blockAgeMinutes = Math.max(
        0,
        Math.floor((now.getTime() - latestBlocked.createdAt.getTime()) / 60000),
      );
      blockAgeBasis = "status-entry";
    } else {
      // Broader fallback: any status entry mentioning blocked at all.
      const anyBlocked = entryRows
        .filter((e) => e.kind === "status" && e.body.toLowerCase().includes("blocked"))
        .sort((a, b) => b.id - a.id)[0];
      if (anyBlocked) {
        blockAgeMinutes = Math.max(
          0,
          Math.floor((now.getTime() - anyBlocked.createdAt.getTime()) / 60000),
        );
        blockAgeBasis = "status-entry";
      } else {
        blockAgeMinutes = Math.max(
          0,
          Math.floor((now.getTime() - lastActivity.getTime()) / 60000),
        );
        blockAgeBasis = "last-activity";
      }
    }
  }

  const ageMs = Math.max(0, now.getTime() - task.createdAt.getTime());
  const ageDays = ageMs / 86400000;
  // A one-hour floor on the denominator keeps a brand-new task's velocity
  // meaningful instead of exploding; it only binds in the first hour.
  const effectiveDays = Math.max(ageDays, 1 / 24);
  const waveVelocityPerDay =
    d.done === 0 ? 0 : Math.round((d.done / effectiveDays) * 1000) / 1000;

  let etaDays: number | null = null;
  if (d.status !== "done" && waveVelocityPerDay > 0) {
    const remaining = d.total - d.done;
    etaDays = remaining <= 0 ? 0 : Math.round((remaining / waveVelocityPerDay) * 100) / 100;
  }

  return {
    taskId: task.id,
    title: task.title,
    status: d.status,
    wavesDone: d.done,
    wavesTotal: d.total,
    healthScore,
    healthBreakdown: breakdown,
    blockAgeMinutes,
    blockAgeBasis,
    waveVelocityPerDay,
    etaDays,
    lastActivityAt: lastActivity.toISOString(),
    createdAt: task.createdAt.toISOString(),
  };
}

// — SQL-aggregate fleet reads (PR #135 follow-up F-69) ————————————————————
// The 3-second poll paths (listTasks, getTelemetry fleet, getFleetHealth,
// getSparklines, computeBusHealth) used to load every task, wave and
// thread entry into memory and filter/count in JS. The tallies those
// paths actually need are aggregated here in SQL — GROUP BY task_id
// with conditional sums and min/max over the timestamp columns — and
// the pure builders in ./logic turn the tallies into the same response
// shapes the row-based computations produce. The only entry rows still
// loaded whole are the genuinely small subsets: currently-running tool
// calls (for currentActivity) and status entries of currently-blocked
// tasks (for block-age derivation, which parses entry bodies).

async function fetchEntryAggregates(ctx: Ctx): Promise<Map<number, EntryAggregate>> {
  const db = ctx.db<typeof schema>();
  const e = schema.threadEntries;
  const rows = await db
    .select({
      taskId: e.taskId,
      entriesTotal: sql<number>`count(*)`,
      updatesCount: sql<number>`coalesce(sum(case when ${e.kind} = 'update' then 1 else 0 end), 0)`,
      repliesCount: sql<number>`coalesce(sum(case when ${e.kind} = 'reply' then 1 else 0 end), 0)`,
      statusChangesCount: sql<number>`coalesce(sum(case when ${e.kind} = 'status' then 1 else 0 end), 0)`,
      firstCreatedAt: sql<number | null>`min(${e.createdAt})`,
      lastCreatedAt: sql<number | null>`max(${e.createdAt})`,
      lastCompletedAt: sql<number | null>`max(${e.completedAt})`,
      lastHeartbeatAt: sql<number | null>`max(${e.heartbeatAt})`,
      callTotal: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' then 1 else 0 end), 0)`,
      callOk: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' and ${e.toolStatus} = 'ok' then 1 else 0 end), 0)`,
      callError: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' and ${e.toolStatus} = 'error' then 1 else 0 end), 0)`,
      callRunning: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' and ${e.toolStatus} = 'running' then 1 else 0 end), 0)`,
      durationSumMs: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' and ${e.durationMs} is not null and ${e.durationMs} > 0 then ${e.durationMs} else 0 end), 0)`,
      durationCount: sql<number>`coalesce(sum(case when ${e.kind} = 'tool_call' and ${e.durationMs} is not null and ${e.durationMs} > 0 then 1 else 0 end), 0)`,
      durationMaxMs: sql<number | null>`max(case when ${e.kind} = 'tool_call' and ${e.durationMs} is not null and ${e.durationMs} > 0 then ${e.durationMs} end)`,
    })
    .from(e)
    .groupBy(e.taskId);
  // Coerce at the boundary (Wave 74.1 round 2, F-4): sql<number> is a
  // type-level promise only — bun:sqlite/Drizzle can hand back bigint
  // or string values for count(*)/sum(case...) aggregates, and a
  // bigint would poison every downstream arithmetic comparison and
  // JSON encoding. Every numeric field passes through Number(...) and
  // every timestamp through Number(...) before it becomes a Date.
  const num = (v: number | bigint | string | null | undefined): number =>
    v === null || v === undefined ? 0 : Number(v);
  const toDate = (n: number | bigint | string | null | undefined): Date | null =>
    n === null || n === undefined ? null : new Date(Number(n));
  return new Map(
    rows.map((r) => [
      r.taskId,
      {
        taskId: r.taskId,
        entriesTotal: num(r.entriesTotal),
        updatesCount: num(r.updatesCount),
        repliesCount: num(r.repliesCount),
        statusChangesCount: num(r.statusChangesCount),
        firstCreatedAt: toDate(r.firstCreatedAt),
        lastCreatedAt: toDate(r.lastCreatedAt),
        lastCompletedAt: toDate(r.lastCompletedAt),
        lastHeartbeatAt: toDate(r.lastHeartbeatAt),
        callTotal: num(r.callTotal),
        callOk: num(r.callOk),
        callError: num(r.callError),
        callRunning: num(r.callRunning),
        durationSumMs: num(r.durationSumMs),
        durationCount: num(r.durationCount),
        durationMaxMs:
          r.durationMaxMs === null || r.durationMaxMs === undefined
            ? null
            : Number(r.durationMaxMs),
      } satisfies EntryAggregate,
    ]),
  );
}

async function fetchWaveAggregates(ctx: Ctx): Promise<Map<number, WaveAggregate>> {
  const db = ctx.db<typeof schema>();
  const w = schema.waves;
  const rows = await db
    .select({
      taskId: w.taskId,
      total: sql<number>`count(*)`,
      done: sql<number>`coalesce(sum(case when ${w.status} = 'done' then 1 else 0 end), 0)`,
      running: sql<number>`coalesce(sum(case when ${w.status} = 'running' then 1 else 0 end), 0)`,
      blocked: sql<number>`coalesce(sum(case when ${w.status} = 'blocked' then 1 else 0 end), 0)`,
      firstBlockedPosition: sql<number | null>`min(case when ${w.status} = 'blocked' then ${w.position} end)`,
      currentPosition: sql<number | null>`min(case when ${w.status} <> 'done' then ${w.position} end)`,
    })
    .from(w)
    .groupBy(w.taskId);
  // Same boundary coercion as fetchEntryAggregates (F-4): counts and
  // min(...) positions are coerced to plain numbers / null, so
  // blocked > 0 in deriveStatusFromWaveAggregate always pairs with a
  // numeric firstBlockedPosition (F-9).
  const numOrNull = (v: number | bigint | string | null | undefined): number | null =>
    v === null || v === undefined ? null : Number(v);
  return new Map(
    rows.map((r) => [
      r.taskId,
      {
        taskId: r.taskId,
        total: Number(r.total),
        done: Number(r.done),
        running: Number(r.running),
        blocked: Number(r.blocked),
        firstBlockedPosition: numOrNull(r.firstBlockedPosition),
        currentPosition: numOrNull(r.currentPosition),
      } satisfies WaveAggregate,
    ]),
  );
}

// The latest currently-running tool call per task — a filtered subset
// (kind + toolStatus in the WHERE clause), not the whole entry log.
async function fetchRunningCallsByTask(ctx: Ctx): Promise<Map<number, EntryRow>> {
  const db = ctx.db<typeof schema>();
  const rows = await db
    .select()
    .from(schema.threadEntries)
    .where(
      and(
        eq(schema.threadEntries.kind, "tool_call"),
        eq(schema.threadEntries.toolStatus, "running"),
      ),
    )
    .orderBy(desc(schema.threadEntries.id));
  const byTask = new Map<number, EntryRow>();
  for (const row of rows) {
    if (!byTask.has(row.taskId)) byTask.set(row.taskId, row);
  }
  return byTask;
}

function computeTaskTelemetryFromAggregate(
  task: TaskRow,
  waveAgg: WaveAggregate,
  agg: EntryAggregate,
): TaskTelemetry {
  const toolCalls = toolCallStatsFromAggregate(agg);
  const completed = toolCalls.ok + toolCalls.error;
  const errorRate = completed > 0 ? toolCalls.error / completed : null;
  let firstActivityAt: string | null = null;
  let lastActivityAt: string | null = null;
  let activeSpanHours = 0;
  if (agg.entriesTotal > 0 && agg.firstCreatedAt) {
    const firstMs = agg.firstCreatedAt.getTime();
    let lastMs = agg.lastCreatedAt?.getTime() ?? firstMs;
    if (agg.lastCompletedAt) lastMs = Math.max(lastMs, agg.lastCompletedAt.getTime());
    if (agg.lastHeartbeatAt) lastMs = Math.max(lastMs, agg.lastHeartbeatAt.getTime());
    firstActivityAt = new Date(firstMs).toISOString();
    lastActivityAt = new Date(lastMs).toISOString();
    activeSpanHours = Math.round(((lastMs - firstMs) / 3600000) * 10) / 10;
  }
  return {
    taskId: task.id,
    title: task.title,
    entriesTotal: agg.entriesTotal,
    updatesCount: agg.updatesCount,
    repliesCount: agg.repliesCount,
    statusChangesCount: agg.statusChangesCount,
    toolCalls,
    errorRate,
    waves: { done: waveAgg.done, total: waveAgg.total },
    firstActivityAt,
    lastActivityAt,
    activeSpanHours,
    gateScore: null,
    tokenSpend: null,
  };
}

function computeFleetTotalsFromAggregates(
  taskCount: number,
  waveAggs: Map<number, WaveAggregate>,
  entryAggs: Map<number, EntryAggregate>,
): FleetTotals {
  const fleet: EntryAggregate = { ...emptyEntryAggregate(0), taskId: 0 };
  let wavesDone = 0;
  let wavesTotal = 0;
  for (const agg of entryAggs.values()) {
    fleet.entriesTotal += agg.entriesTotal;
    fleet.updatesCount += agg.updatesCount;
    fleet.repliesCount += agg.repliesCount;
    fleet.statusChangesCount += agg.statusChangesCount;
    fleet.callTotal += agg.callTotal;
    fleet.callOk += agg.callOk;
    fleet.callError += agg.callError;
    fleet.callRunning += agg.callRunning;
    fleet.durationSumMs += agg.durationSumMs;
    fleet.durationCount += agg.durationCount;
    if (agg.durationMaxMs !== null) {
      fleet.durationMaxMs =
        fleet.durationMaxMs === null
          ? agg.durationMaxMs
          : Math.max(fleet.durationMaxMs, agg.durationMaxMs);
    }
  }
  for (const agg of waveAggs.values()) {
    wavesDone += agg.done;
    wavesTotal += agg.total;
  }
  const toolCalls = toolCallStatsFromAggregate(fleet);
  const completed = toolCalls.ok + toolCalls.error;
  return {
    taskCount,
    entriesTotal: fleet.entriesTotal,
    updatesCount: fleet.updatesCount,
    repliesCount: fleet.repliesCount,
    statusChangesCount: fleet.statusChangesCount,
    toolCalls,
    errorRate: completed > 0 ? toolCalls.error / completed : null,
    waves: { done: wavesDone, total: wavesTotal },
  };
}

function makeExcerpt(
  text: string,
  queryLower: string,
): { excerpt: string; matched: boolean } {
  const lower = text.toLowerCase();
  const idx = lower.indexOf(queryLower);
  if (idx < 0) return { excerpt: "", matched: false };
  const start = Math.max(0, idx - 50);
  const end = Math.min(text.length, idx + queryLower.length + 90);
  let excerpt = text.slice(start, end).replace(/\s+/g, " ").trim();
  if (start > 0) excerpt = `…${excerpt}`;
  if (end < text.length) excerpt = `${excerpt}…`;
  return { excerpt, matched: true };
}

const searchResult = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  entryId: z.number(),
  kind: entryKind,
  toolName: z.string().nullable(),
  toolStatus: z.enum(["ok", "error", "running"]).nullable(),
  createdAt: z.string(),
  excerpt: z.string(),
  matchedField: z.enum(["body", "callSummary", "toolName"]),
});
type SearchResult = z.infer<typeof searchResult>;

const searchFilterOut = z.object({
  id: z.number(),
  name: z.string(),
  query: z.string(),
  taskId: z.number().nullable(),
  kind: entryKind.nullable(),
  toolStatus: z.enum(["ok", "error", "running"]).nullable(),
  createdAt: z.string(),
});
type SearchFilterOut = z.infer<typeof searchFilterOut>;

// — Enterprise shell: export, backup/restore, alert routing (Wave 8) ——————
// The full export is one structured payload: every task (with its chain
// head fields and tracker-sync record), every wave, every thread entry,
// every saved search filter, plus a flat trackerSyncs list drawn from the
// task rows. A backup stores exactly this payload as JSON in the snapshots
// table. Restore is additive-safe: it only inserts, never deletes or
// updates; a snapshot task whose id already exists is skipped whole (with
// its waves and entries) and reported in skippedTaskIds.

const exportTask = z.object({
  id: z.number(),
  title: z.string(),
  prompt: z.string(),
  upliftedPrompt: z.string().nullable(),
  statusOverride: taskStatus.nullable(),
  slaLimitMinutes: z.number().nullable(),
  chainHeadHash: z.string().nullable(),
  chainHeadEntryId: z.number().nullable(),
  chainGenesisEntryId: z.number().nullable(),
  chainCheckpoint: z.string().nullable(),
  trackerSync: trackerSync.nullable(),
  createdAt: z.string(),
  updatedAt: z.string(),
});
type ExportTask = z.infer<typeof exportTask>;

const exportWave = z.object({
  id: z.number(),
  taskId: z.number(),
  position: z.number(),
  title: z.string(),
  detail: z.string(),
  status: waveStatus,
  createdAt: z.string(),
  updatedAt: z.string(),
  // Defaulted so payloads written before the column existed still
  // parse (restore falls back to updatedAt for those).
  statusChangedAt: z.string().default(""),
});

const exportEvidence = z.object({
  id: z.number(),
  entryId: z.number(),
  taskId: z.number(),
  kind: evidenceKind,
  label: z.string(),
  url: z.string().nullable(),
  textValue: z.string().nullable(),
  createdAt: z.string(),
});


const exportEntry = entryOut.extend({ taskId: z.number() });

const exportPayload = z.object({
  exportedAt: z.string(),
  tasks: z.array(exportTask),
  waves: z.array(exportWave),
  entries: z.array(exportEntry),
  searchFilters: z.array(searchFilterOut),
  trackerSyncs: z.array(z.object({ taskId: z.number(), trackerSync })),
  // Evidence rides along (PR #135 review F-60) so a restored task
  // keeps the attachments its verifier outcomes depend on. Defaulted:
  // payloads written before evidence was exported still parse, and
  // restore exactly what they hold.
  evidence: z.array(exportEvidence).default([]),
});
type ExportPayload = z.infer<typeof exportPayload>;

async function buildExportPayload(ctx: Ctx): Promise<ExportPayload> {
  const db = ctx.db<typeof schema>();
  const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
  const waveRows = await db.select().from(schema.waves).orderBy(asc(schema.waves.id));
  const entryRows = await db
    .select()
    .from(schema.threadEntries)
    .orderBy(asc(schema.threadEntries.id));
  const filterRows = await db
    .select()
    .from(schema.searchFilters)
    .orderBy(asc(schema.searchFilters.id));
  const tasks: ExportTask[] = taskRows.map((t) => ({
    id: t.id,
    title: t.title,
    prompt: t.prompt,
    upliftedPrompt: t.upliftedPrompt,
    statusOverride: t.statusOverride,
    slaLimitMinutes: t.slaLimitMinutes,
    chainHeadHash: t.chainHeadHash,
    chainHeadEntryId: t.chainHeadEntryId,
    chainGenesisEntryId: t.chainGenesisEntryId,
    chainCheckpoint: t.chainCheckpoint,
    trackerSync: normalizeTrackerSync(t.trackerSync),
    createdAt: t.createdAt.toISOString(),
    updatedAt: t.updatedAt.toISOString(),
  }));
  return {
    exportedAt: new Date().toISOString(),
    tasks,
    waves: waveRows.map((w) => ({
      id: w.id,
      taskId: w.taskId,
      position: w.position,
      title: w.title,
      detail: w.detail,
      status: w.status,
      createdAt: w.createdAt.toISOString(),
      updatedAt: w.updatedAt.toISOString(),
      statusChangedAt: w.statusChangedAt.toISOString(),
    })),
    entries: entryRows.map((e) => ({ taskId: e.taskId, ...toEntryOut(e) })),
    evidence: (await db.select().from(schema.evidence).orderBy(asc(schema.evidence.id))).map((ev) => ({
      id: ev.id,
      entryId: ev.entryId,
      taskId: ev.taskId,
      kind: ev.kind,
      label: ev.label,
      url: ev.url,
      textValue: ev.textValue,
      createdAt: ev.createdAt.toISOString(),
    })),
    searchFilters: filterRows.map((row) => ({
      id: row.id,
      name: row.name,
      query: row.query,
      taskId: row.taskId,
      kind: row.kind,
      toolStatus: row.toolStatus,
      createdAt: row.createdAt.toISOString(),
    })),
    trackerSyncs: tasks
      .filter(
        (t): t is ExportTask & { trackerSync: TrackerSyncInput } =>
          t.trackerSync !== null,
      )
      .map((t) => ({ taskId: t.id, trackerSync: t.trackerSync })),
  };
}

const backupSummary = z.object({
  id: z.number(),
  name: z.string(),
  createdAt: z.string(),
  taskCount: z.number(),
  waveCount: z.number(),
  entryCount: z.number(),
  filterCount: z.number(),
});
type BackupSummary = z.infer<typeof backupSummary>;

type SnapshotRow = typeof schema.snapshots.$inferSelect;

// Backups written before Wave 19 have no attribution fields on their
// entries; fill them with null so old snapshots still parse and restore.
function normalizeExportJson(raw: unknown): unknown {
  if (raw === null || typeof raw !== "object") return raw;
  const obj = raw as Record<string, unknown>;
  if (!Array.isArray(obj.entries)) return raw;
  return {
    ...obj,
    entries: obj.entries.map((e) => {
      if (e === null || typeof e !== "object") return e;
      const entry = e as Record<string, unknown>;
      return {
        seat: null,
        sessionId: null,
        model: null,
        ...entry,
      };
    }),
  };
}

function summarizeBackup(row: SnapshotRow): BackupSummary {
  let taskCount = 0;
  let waveCount = 0;
  let entryCount = 0;
  let filterCount = 0;
  try {
    const parsed = exportPayload.safeParse(normalizeExportJson(JSON.parse(row.payload)));
    if (parsed.success) {
      taskCount = parsed.data.tasks.length;
      waveCount = parsed.data.waves.length;
      entryCount = parsed.data.entries.length;
      filterCount = parsed.data.searchFilters.length;
    }
  } catch {
    // A payload that no longer parses reports zero counts rather than
    // failing the whole list; restore will surface the parse error.
  }
  return {
    id: row.id,
    name: row.name,
    createdAt: row.createdAt.toISOString(),
    taskCount,
    waveCount,
    entryCount,
    filterCount,
  };
}

const restoreReport = z.object({
  backupId: z.number(),
  backupName: z.string(),
  restoredTaskIds: z.array(z.number()),
  skippedTaskIds: z.array(z.number()),
  restoredWaves: z.number(),
  restoredEntries: z.number(),
  skippedEntries: z.number(),
  restoredFilters: z.number(),
  skippedFilters: z.number(),
  restoredEvidence: z.number(),
  skippedEvidence: z.number(),
  // Restore-time integrity findings (PR #135 review F-60): a restored
  // task whose audit chain does not verify is named here instead of
  // surfacing later as an unexplained mismatch.
  warnings: z.array(z.string()),
});
type RestoreReport = z.infer<typeof restoreReport>;

const alertRouting = z.object({
  quietHours: z.object({
    start: z.string(),
    end: z.string(),
    timezone: z.string(),
    label: z.string(),
  }),
  rules: z.array(
    z.object({
      severity: z.enum(["high", "medium", "low"]),
      events: z.array(z.string()),
      destinations: z.array(z.string()),
      deferredDuringQuietHours: z.boolean(),
    }),
  ),
  shareLinks: z.object({
    available: z.literal(false),
    note: z.string(),
  }),
});
type AlertRouting = z.infer<typeof alertRouting>;

// — Attribution, SLOs, conditional alerts (Wave 19) ———————————————————————
// Attribution: tool-call entries may carry seat / sessionId / model,
// recorded only when the caller supplies them at log time. Nothing is
// ever backfilled: an entry without them is "unattributed", and the
// coverage fraction is reported so the gap stays visible.
//
// SLOs: programme classes are derived from wave count (large ≥8,
// standard 4–7, small ≤3). Targets are initial targets set by Wave 19 —
// adjustable, shown as targets, never as facts. Everything is computed
// at read time from the record; nothing is stored.
//
// Conditional alerts: the rule "notify only if a block persists beyond
// N minutes" (default 60), evaluated at read time over currently-blocked
// tasks so the reconcile path can gate notification on persistence.

const attributionFields = {
  seat: z.string().trim().min(1).max(120).optional(),
  sessionId: z.string().trim().min(1).max(120).optional(),
  model: z.string().trim().min(1).max(120).optional(),
};

function attributionOf(e: EntryRow): {
  seat: string | null;
  sessionId: string | null;
  model: string | null;
  attributed: boolean;
} {
  const seat = e.seat?.trim() ? e.seat : null;
  const sessionId = e.sessionId?.trim() ? e.sessionId : null;
  const model = e.model?.trim() ? e.model : null;
  return { seat, sessionId, model, attributed: seat !== null || sessionId !== null || model !== null };
}

const seatStat = z.object({
  seat: z.string(),
  calls: z.number(),
  ok: z.number(),
  error: z.number(),
  running: z.number(),
  errorRate: z.number().nullable(),
  totalDurationMs: z.number(),
  avgDurationMs: z.number().nullable(),
  tasksTouched: z.number(),
});
type SeatStat = z.infer<typeof seatStat>;

const modelStat = z.object({
  model: z.string(),
  calls: z.number(),
  ok: z.number(),
  error: z.number(),
  running: z.number(),
  errorRate: z.number().nullable(),
  totalDurationMs: z.number(),
  avgDurationMs: z.number().nullable(),
  tasksTouched: z.number(),
});
type ModelStat = z.infer<typeof modelStat>;

const seatStatsResponse = z.object({
  generatedAt: z.string(),
  totalCalls: z.number(),
  attributedCalls: z.number(),
  unattributedCalls: z.number(),
  coverage: z.number().nullable(),
  seats: z.array(seatStat),
  models: z.array(modelStat),
});
type SeatStatsResponse = z.infer<typeof seatStatsResponse>;

function aggregateCalls(
  calls: EntryRow[],
): { ok: number; error: number; running: number; errorRate: number | null; totalDurationMs: number; avgDurationMs: number | null; tasksTouched: number } {
  const ok = calls.filter((e) => e.toolStatus === "ok").length;
  const error = calls.filter((e) => e.toolStatus === "error").length;
  const running = calls.filter((e) => e.toolStatus === "running").length;
  const durations = calls
    .map((e) => e.durationMs)
    .filter((d): d is number => d !== null && d !== undefined && d > 0);
  const totalDurationMs = durations.reduce((sum, d) => sum + d, 0);
  const completed = ok + error;
  return {
    ok,
    error,
    running,
    errorRate: completed > 0 ? error / completed : null,
    totalDurationMs,
    avgDurationMs: durations.length > 0 ? Math.round(totalDurationMs / durations.length) : null,
    tasksTouched: new Set(calls.map((e) => e.taskId)).size,
  };
}

function computeSeatStats(entryRows: EntryRow[], now: Date): SeatStatsResponse {
  const calls = entryRows.filter((e) => e.kind === "tool_call");
  const attributedCalls = calls.filter((e) => attributionOf(e).attributed).length;

  const bySeat = new Map<string, EntryRow[]>();
  for (const e of calls) {
    const key = attributionOf(e).seat ?? "unattributed";
    const list = bySeat.get(key) ?? [];
    list.push(e);
    bySeat.set(key, list);
  }
  if (!bySeat.has("unattributed")) bySeat.set("unattributed", []);
  const seats: SeatStat[] = [...bySeat.entries()]
    .map(([seat, rows]) => ({ seat, calls: rows.length, ...aggregateCalls(rows) }))
    .sort((a, b) => {
      if (a.seat === "unattributed") return 1;
      if (b.seat === "unattributed") return -1;
      return b.calls - a.calls || a.seat.localeCompare(b.seat);
    });

  const byModel = new Map<string, EntryRow[]>();
  for (const e of calls) {
    const model = attributionOf(e).model;
    if (model === null) continue;
    const list = byModel.get(model) ?? [];
    list.push(e);
    byModel.set(model, list);
  }
  const models: ModelStat[] = [...byModel.entries()]
    .map(([model, rows]) => ({ model, calls: rows.length, ...aggregateCalls(rows) }))
    .sort((a, b) => b.calls - a.calls || a.model.localeCompare(b.model));

  return {
    generatedAt: now.toISOString(),
    totalCalls: calls.length,
    attributedCalls,
    unattributedCalls: calls.length - attributedCalls,
    coverage: calls.length > 0 ? attributedCalls / calls.length : null,
    seats,
    models,
  };
}

const sloClassName = z.enum(["large", "standard", "small"]);
type SloClassName = z.infer<typeof sloClassName>;

const SLO_TARGETS: Record<
  SloClassName,
  { noBlockCompletionRate: number; medianBlockMinutes: number; waveRange: string }
> = {
  large: { noBlockCompletionRate: 0.7, medianBlockMinutes: 240, waveRange: "8+ waves" },
  standard: { noBlockCompletionRate: 0.8, medianBlockMinutes: 120, waveRange: "4–7 waves" },
  small: { noBlockCompletionRate: 0.9, medianBlockMinutes: 60, waveRange: "3 or fewer waves" },
};
const SLO_TARGET_NOTE =
  "Initial targets set by Wave 19 — adjustable. Targets are goals to measure against, not facts about the record.";

function sloClassOf(waveCount: number): SloClassName {
  if (waveCount >= 8) return "large";
  if (waveCount >= 4) return "standard";
  return "small";
}

// (The median helper `medianOf` already exists below, with the anomaly
// computations; the SLO computation reuses it.)

// Blocked periods for one task, from its status entries — the same
// pairing the post-mortem uses: a period starts at a block-start status
// entry and ends at the next status entry recording a move away from
// blocked; an unclosed period on a still-blocked task runs to now, and
// an unclosed period on a task no longer blocked closes at last
// activity. A currently-blocked task with no block-start entry at all
// (e.g. created with a blocked wave) gets one period from its creation.
function computeBlockPeriods(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date,
): { durationsMinutes: number[]; everBlocked: boolean } {
  const derived = deriveStatus(task, waveRows);
  const sorted = [...entryRows].sort((a, b) => a.id - b.id);
  const statusEntries = sorted.filter((e) => e.kind === "status");
  const lastActivity = computeLastActivity(task, sorted);
  const durations: number[] = [];
  let sawStart = false;
  for (let i = 0; i < statusEntries.length; i++) {
    const entry = statusEntries[i];
    if (!entry || !isBlockStartEntry(entry)) continue;
    sawStart = true;
    let endEntry: EntryRow | null = null;
    for (let j = i + 1; j < statusEntries.length; j++) {
      const candidate = statusEntries[j];
      if (candidate && isBlockEndEntry(candidate)) {
        endEntry = candidate;
        break;
      }
    }
    let endMs: number;
    if (endEntry) endMs = endEntry.createdAt.getTime();
    else if (derived.status === "blocked") endMs = now.getTime();
    else endMs = lastActivity.getTime();
    durations.push(Math.max(0, Math.floor((endMs - entry.createdAt.getTime()) / 60000)));
  }
  if (!sawStart && derived.status === "blocked") {
    durations.push(Math.max(0, Math.floor((now.getTime() - task.createdAt.getTime()) / 60000)));
  }
  const everBlocked =
    sawStart ||
    derived.status === "blocked" ||
    task.statusOverride === "blocked" ||
    waveRows.some((w) => w.status === "blocked");
  return { durationsMinutes: durations, everBlocked };
}

const sloClassStatus = z.object({
  class: sloClassName,
  waveRange: z.string(),
  taskCount: z.number(),
  completedCount: z.number(),
  everBlockedCount: z.number(),
  completedWithoutBlockCount: z.number(),
  noBlockCompletionRate: z.number().nullable(),
  noBlockTarget: z.number(),
  medianBlockMinutes: z.number().nullable(),
  medianBlockTargetMinutes: z.number(),
  rateBudgetRemaining: z.number().nullable(),
  medianBudgetRemainingMinutes: z.number().nullable(),
  budgetStatus: z.enum(["within budget", "budget exhausted"]),
  budgetNote: z.string(),
});
type SloClassStatus = z.infer<typeof sloClassStatus>;

const sloStatusResponse = z.object({
  generatedAt: z.string(),
  targetNote: z.string(),
  classes: z.array(sloClassStatus),
});
type SloStatusResponse = z.infer<typeof sloStatusResponse>;

function computeSloStatus(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date,
): SloStatusResponse {
  const classes: SloClassStatus[] = (["large", "standard", "small"] as SloClassName[]).map(
    (cls) => {
      const target = SLO_TARGETS[cls];
      const classTasks = taskRows.filter(
        (t) => sloClassOf(waveRows.filter((w) => w.taskId === t.id).length) === cls,
      );
      let completedCount = 0;
      let everBlockedCount = 0;
      let completedWithoutBlockCount = 0;
      const allDurations: number[] = [];
      for (const task of classTasks) {
        const taskWaves = waveRows.filter((w) => w.taskId === task.id);
        const taskEntries = entryRows.filter((e) => e.taskId === task.id);
        const derived = deriveStatus(task, taskWaves);
        const periods = computeBlockPeriods(task, taskWaves, taskEntries, now);
        if (periods.everBlocked) everBlockedCount += 1;
        if (derived.status === "done") {
          completedCount += 1;
          if (!periods.everBlocked) completedWithoutBlockCount += 1;
        }
        allDurations.push(...periods.durationsMinutes);
      }
      const noBlockCompletionRate =
        completedCount > 0 ? completedWithoutBlockCount / completedCount : null;
      const medianBlockMinutes = medianOf(allDurations);
      const rateBudgetRemaining =
        noBlockCompletionRate !== null
          ? Math.round((noBlockCompletionRate - target.noBlockCompletionRate) * 1000) / 1000
          : null;
      const medianBudgetRemainingMinutes =
        medianBlockMinutes !== null
          ? Math.round((target.medianBlockMinutes - medianBlockMinutes) * 10) / 10
          : null;
      const rateBreached = rateBudgetRemaining !== null && rateBudgetRemaining < 0;
      const medianBreached =
        medianBudgetRemainingMinutes !== null && medianBudgetRemainingMinutes < 0;
      const budgetStatus: "within budget" | "budget exhausted" =
        rateBreached || medianBreached ? "budget exhausted" : "within budget";
      const parts: string[] = [];
      if (noBlockCompletionRate === null) {
        parts.push("No completed programmes in this class yet, so the completion rate has nothing to measure.");
      } else {
        const points = Math.abs(rateBudgetRemaining ?? 0) * 100;
        parts.push(
          `No-block completion ${(noBlockCompletionRate * 100).toFixed(1)}% against a ${(target.noBlockCompletionRate * 100).toFixed(0)}% target — ${rateBreached ? `${points.toFixed(1)} points over` : `${points.toFixed(1)} points inside`} the rate budget.`,
        );
      }
      if (medianBlockMinutes === null) {
        parts.push("No blocked periods recorded in this class, so there is no median block duration to measure.");
      } else {
        parts.push(
          `Median block ${medianBlockMinutes} min against a ${target.medianBlockMinutes} min target — ${medianBreached ? "over" : "inside"} the duration budget.`,
        );
      }
      parts.push(budgetStatus === "within budget" ? "Within budget." : "Budget exhausted.");
      return {
        class: cls,
        waveRange: target.waveRange,
        taskCount: classTasks.length,
        completedCount,
        everBlockedCount,
        completedWithoutBlockCount,
        noBlockCompletionRate,
        noBlockTarget: target.noBlockCompletionRate,
        medianBlockMinutes,
        medianBlockTargetMinutes: target.medianBlockMinutes,
        rateBudgetRemaining,
        medianBudgetRemainingMinutes,
        budgetStatus,
        budgetNote: parts.join(" "),
      };
    },
  );
  return { generatedAt: now.toISOString(), targetNote: SLO_TARGET_NOTE, classes };
}

// Block age for a currently-blocked task — the same derivation fleet
// health uses: the latest status entry recording a move into blocked,
// falling back to last activity. Returns the start instant so callers
// can show when the block began, not just its age.
function computeBlockAge(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date,
): { ageMinutes: number; basis: "status-entry" | "last-activity"; since: Date } | null {
  const derived = deriveStatus(task, waveRows);
  if (derived.status !== "blocked") return null;
  const blockedEntries = entryRows
    .filter((e) => e.kind === "status")
    .filter((e) => recordsMoveIntoBlocked(e.body))
    .sort((a, b) => b.id - a.id);
  const latest = blockedEntries[0];
  if (latest) {
    return {
      ageMinutes: Math.max(0, Math.floor((now.getTime() - latest.createdAt.getTime()) / 60000)),
      basis: "status-entry",
      since: latest.createdAt,
    };
  }
  const anyBlocked = entryRows
    .filter((e) => e.kind === "status" && e.body.toLowerCase().includes("blocked"))
    .sort((a, b) => b.id - a.id)[0];
  if (anyBlocked) {
    return {
      ageMinutes: Math.max(0, Math.floor((now.getTime() - anyBlocked.createdAt.getTime()) / 60000)),
      basis: "status-entry",
      since: anyBlocked.createdAt,
    };
  }
  const lastActivity = computeLastActivity(task, entryRows);
  return {
    ageMinutes: Math.max(0, Math.floor((now.getTime() - lastActivity.getTime()) / 60000)),
    basis: "last-activity",
    since: lastActivity,
  };
}

const conditionalAlertItem = z.object({
  taskId: z.number(),
  title: z.string(),
  statusLine: z.string(),
  blockAgeMinutes: z.number(),
  blockedSince: z.string(),
  blockAgeBasis: z.enum(["status-entry", "last-activity"]),
  minutesRemaining: z.number().nullable(),
});
type ConditionalAlertItem = z.infer<typeof conditionalAlertItem>;

const conditionalAlertsResponse = z.object({
  generatedAt: z.string(),
  rule: z.string(),
  thresholdMinutes: z.number(),
  blockedCount: z.number(),
  alerting: z.array(conditionalAlertItem),
  pending: z.array(conditionalAlertItem),
});
type ConditionalAlertsResponse = z.infer<typeof conditionalAlertsResponse>;

function computeConditionalAlerts(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  thresholdMinutes: number,
  now: Date,
): ConditionalAlertsResponse {
  const alerting: ConditionalAlertItem[] = [];
  const pending: ConditionalAlertItem[] = [];
  for (const task of taskRows) {
    const taskWaves = waveRows.filter((w) => w.taskId === task.id);
    const taskEntries = entryRows.filter((e) => e.taskId === task.id);
    const age = computeBlockAge(task, taskWaves, taskEntries, now);
    if (!age) continue;
    const derived = deriveStatus(task, taskWaves);
    const item: ConditionalAlertItem = {
      taskId: task.id,
      title: task.title,
      statusLine: derived.statusLine,
      blockAgeMinutes: age.ageMinutes,
      blockedSince: age.since.toISOString(),
      blockAgeBasis: age.basis,
      minutesRemaining: age.ageMinutes >= thresholdMinutes ? null : thresholdMinutes - age.ageMinutes,
    };
    if (age.ageMinutes >= thresholdMinutes) alerting.push(item);
    else pending.push(item);
  }
  alerting.sort((a, b) => b.blockAgeMinutes - a.blockAgeMinutes);
  pending.sort((a, b) => a.blockAgeMinutes - b.blockAgeMinutes);
  return {
    generatedAt: now.toISOString(),
    rule: `Notify only if a block persists beyond ${thresholdMinutes} minutes`,
    thresholdMinutes,
    blockedCount: alerting.length + pending.length,
    alerting,
    pending,
  };
}

// — Timeline replay, fleet diff, natural-language query (Wave 9) ————————
// All three features are computed at read time from thread entries and
// wave records; nothing is stored. Honesty rule: where a wave's status at
// a past moment cannot be derived from a status entry or from the wave
// record's own timestamps, it is reported as "unknown" rather than guessed.

const waveStatusAtTime = z.enum(["pending", "running", "done", "blocked", "unknown"]);

const waveAtTime = z.object({
  waveId: z.number(),
  position: z.number(),
  title: z.string(),
  statusAtTime: waveStatusAtTime,
  existed: z.boolean(),
  basis: z.string(),
  sourceEntryId: z.number().nullable(),
});
type WaveAtTime = z.infer<typeof waveAtTime>;

const taskAtTimeResponse = z.object({
  taskId: z.number(),
  title: z.string(),
  at: z.string(),
  taskStatus: taskStatus,
  taskStatusLine: z.string(),
  statusManual: z.boolean(),
  statusCertain: z.boolean(),
  waves: z.array(waveAtTime),
  entryCount: z.number(),
  lastEntry: entryOut.nullable(),
});
type TaskAtTimeResponse = z.infer<typeof taskAtTimeResponse>;

// parseWaveTransition and waveTransitionMatches live in ./logic (pure,
// unit-tested): the parse anchors on the trailing "[#id]: from → to"
// segment so wave titles containing ": word → word" cannot be mistaken
// for the transition (PR #135 follow-up F-107), and a transition belongs
// to a wave by its stable id when the entry carries one (PR #135 review
// F-12), falling back to position for entries written before the id was
// recorded.

// parseTaskStatusOverride lives in ./logic (pure, unit-tested): it
// requires the canonical position — setTaskStatus writes the override
// phrase at the START of the entry body — so the phrase quoted or
// forged later in a body no longer reads as an override (Wave 74.1
// round 2, F-7).

function isWaveStatus(v: string): v is WaveStatus {
  return v === "pending" || v === "running" || v === "done" || v === "blocked";
}

// True when a status entry body records a move INTO blocked: a wave
// transition whose target is blocked, a task status set to blocked, or
// the equivalent free-form phrasing (PR #135 review F-14). A transition
// OUT of blocked ("blocked → running") is an unblock and must never
// count — the loose 'blocked' + '→' clause it replaces also matched
// unblocks, resetting reported block ages to the unblock time while
// the task was still blocked another way.
function recordsMoveIntoBlocked(body: string): boolean {
  const transition = parseWaveTransition(body);
  if (transition) return transition.to === "blocked";
  const override = parseTaskStatusOverride(body);
  if (override.isOverrideEntry) return override.override === "blocked";
  const b = body.toLowerCase();
  return b.includes("→ blocked") || b.includes("set to blocked") || b.includes("status blocked");
}

function computeWaveAtTime(
  wave: WaveRow,
  entriesUpTo: EntryRow[],
  at: Date,
): WaveAtTime {
  if (wave.createdAt.getTime() > at.getTime()) {
    return {
      waveId: wave.id,
      position: wave.position,
      title: wave.title,
      statusAtTime: "unknown",
      existed: false,
      basis: "Wave had not been created yet at that time",
      sourceEntryId: null,
    };
  }
  // Latest wave-transition status entry for this wave at or before `at`.
  let latest: { entry: EntryRow; to: string } | null = null;
  for (const e of entriesUpTo) {
    if (e.kind !== "status") continue;
    const parsed = parseWaveTransition(e.body);
    if (!parsed) continue;
    if (!waveTransitionMatches(parsed, wave)) continue;
    if (!latest || e.id > latest.entry.id) latest = { entry: e, to: parsed.to };
  }
  if (latest && isWaveStatus(latest.to)) {
    return {
      waveId: wave.id,
      position: wave.position,
      title: wave.title,
      statusAtTime: latest.to,
      existed: true,
      // Title/position are the wave's CURRENT values (PR #135 review
      // F-54): when the wave row changed after `at` (a Planner move),
      // the basis says so instead of presenting them as the past plan.
      basis:
        wave.updatedAt.getTime() > at.getTime()
          ? `Derived from status entry #${latest.entry.id} · title/position as currently recorded — the wave changed again after this time`
          : `Derived from status entry #${latest.entry.id}`,
      sourceEntryId: latest.entry.id,
    };
  }
  // No transition entry: use the wave record's own status clock.
  // statusChangedAt moves only on status changes (PR #135 review
  // F-53/F-55) — updatedAt is rewritten by Planner resequence/split
  // moves and must never stand in as status evidence. If the status
  // last changed at or before `at`, the current status is the status
  // at `at`; if it never changed after creation, it is the creation
  // status.
  if (wave.statusChangedAt.getTime() <= at.getTime()) {
    return {
      waveId: wave.id,
      position: wave.position,
      title: wave.title,
      statusAtTime: wave.status,
      existed: true,
      basis:
        wave.statusChangedAt.getTime() === wave.createdAt.getTime()
          ? "Wave record — status never changed after creation"
          : "Wave record — status last changed at or before this time",
      sourceEntryId: null,
    };
  }
  return {
    waveId: wave.id,
    position: wave.position,
    title: wave.title,
    statusAtTime: "unknown",
    existed: true,
    basis: "Unknown at that time — the wave changed after this moment and no status entry records its earlier state",
    sourceEntryId: null,
  };
}

function computeTaskAtTime(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  at: Date,
  throughEntryId?: number,
): TaskAtTimeResponse {
  // Entry evidence is bounded by ENTRY ID when throughEntryId is given
  // (the digest's before/after replays, Wave 74.1 round 2 F-3): the
  // replay then considers exactly the entries with id <= throughEntryId,
  // so a same-millisecond neighbour with a higher id can never leak
  // into a "before" state the way a pure timestamp filter allowed.
  // `at` still governs the wave record's own time-based fallbacks
  // (existence, statusChangedAt), as in the unbounded time-travel path.
  const entriesUpTo =
    throughEntryId === undefined
      ? entryRows.filter((e) => e.createdAt.getTime() <= at.getTime())
      : entryRows.filter((e) => e.id <= throughEntryId);
  const sortedWaves = [...waveRows].sort((a, b) => a.position - b.position);
  const wavesAt: WaveAtTime[] = sortedWaves.map((w) => computeWaveAtTime(w, entriesUpTo, at));
  const existedWaves = wavesAt.filter((w) => w.existed);
  const hasUnknown = existedWaves.some((w) => w.statusAtTime === "unknown");

  // Task status override in force at `at`: latest override entry up to `at`.
  // Only entries at or after task creation count; seeded tasks have no such
  // entries, so their override at any time is the stored one only if the
  // task already existed — but without an entry we cannot date it, so for
  // times before the first entry we treat override as unknown and fall back
  // to wave-derived. If the task was created after `at`, there are no entries.
  let overrideAt: TaskStatus | null = null;
  let overrideSeen = false;
  for (const e of entriesUpTo) {
    if (e.kind !== "status") continue;
    const parsed = parseTaskStatusOverride(e.body);
    if (parsed.isOverrideEntry) {
      overrideAt = parsed.override;
      overrideSeen = true;
    }
  }
  // Only an override ENTRY at or before `at` establishes a manual
  // status at `at` (PR #135 review F-99): the stored override's
  // updatedAt proves it existed by the last update, not that it was in
  // force at `at`, so it is never projected into the past — the replay
  // falls back to the wave-derived status instead of presenting a
  // possibly-later override as history.
  let statusManual = overrideSeen && overrideAt !== null;
  let effectiveOverride: TaskStatus | null = overrideSeen ? overrideAt : null;

  const done = existedWaves.filter((w) => w.statusAtTime === "done").length;
  const running = existedWaves.filter((w) => w.statusAtTime === "running").length;
  const blocked = existedWaves.filter((w) => w.statusAtTime === "blocked").length;
  const total = existedWaves.length;
  const ticked = `${done} of ${total} wave${total === 1 ? "" : "s"} ticked`;

  let status: TaskStatus;
  let statusLine: string;
  if (effectiveOverride !== null) {
    status = effectiveOverride;
    statusManual = true;
    statusLine =
      status === "done" && total > 0 && done === total
        ? `All ${total} wave${total === 1 ? "" : "s"} complete`
        : `${status.toUpperCase()} — ${ticked}`;
  } else if (total > 0 && done === total) {
    status = "done";
    statusLine = `All ${total} wave${total === 1 ? "" : "s"} complete`;
  } else if (blocked > 0) {
    const firstBlocked = existedWaves.find((w) => w.statusAtTime === "blocked");
    status = "blocked";
    statusLine = `Wave ${firstBlocked?.position ?? "?"} of ${total} BLOCKED — ${ticked}`;
  } else if (running > 0 || done > 0) {
    const current = existedWaves.find((w) => w.statusAtTime !== "done" && w.statusAtTime !== "unknown");
    status = "running";
    statusLine = total === 0 ? "No waves yet" : `Wave ${current?.position ?? total} of ${total} RUNNING — ${ticked}`;
  } else if (total === 0) {
    status = "waiting";
    statusLine = "No waves yet";
  } else if (hasUnknown && done === 0 && running === 0 && blocked === 0) {
    status = "waiting";
    statusLine = `WAITING — ${ticked} (some wave states unknown at that time)`;
  } else {
    status = "waiting";
    statusLine = `WAITING — ${ticked}`;
  }
  if (hasUnknown && effectiveOverride === null) {
    // Keep the line honest about uncertainty.
    if (!statusLine.includes("unknown")) statusLine = `${statusLine} · some wave states unknown at that time`;
  }

  const lastEntryRow = entriesUpTo.length > 0 ? entriesUpTo[entriesUpTo.length - 1] ?? null : null;
  return {
    taskId: task.id,
    title: task.title,
    at: at.toISOString(),
    taskStatus: status,
    taskStatusLine: statusLine,
    statusManual,
    statusCertain: !hasUnknown,
    waves: wavesAt,
    entryCount: entriesUpTo.length,
    lastEntry: lastEntryRow ? toEntryOut(lastEntryRow) : null,
  };
}

const diffWaveTicked = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  waveId: z.number().nullable(),
  position: z.number(),
  waveTitle: z.string(),
  entryId: z.number(),
  at: z.string(),
});
const diffStatusChange = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  fromStatus: taskStatus,
  toStatus: taskStatus,
  evidenceEntryIds: z.array(z.number()),
});
const diffEntriesPerTask = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  count: z.number(),
  entryIds: z.array(z.number()),
});
const diffToolCallItem = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  entryId: z.number(),
  toolName: z.string().nullable(),
  toolStatus: z.enum(["ok", "error"]),
  at: z.string(),
  summary: z.string(),
});
const fleetDiff = z.object({
  from: z.string(),
  to: z.string(),
  wavesTicked: z.array(diffWaveTicked),
  statusChanges: z.array(diffStatusChange),
  entriesAddedPerTask: z.array(diffEntriesPerTask),
  toolCallsCompleted: z.number(),
  toolCallsFailed: z.number(),
  toolCallItems: z.array(diffToolCallItem),
  totalEntriesAdded: z.number(),
});
type FleetDiff = z.infer<typeof fleetDiff>;

function computeFleetDiff(
  taskRows: TaskRow[],
  allWaves: WaveRow[],
  allEntries: EntryRow[],
  from: Date,
  to: Date,
): FleetDiff {
  const titles = new Map(taskRows.map((t) => [t.id, t.title]));
  const inWindow = (d: Date) => d.getTime() > from.getTime() && d.getTime() <= to.getTime();

  const wavesTicked: z.infer<typeof diffWaveTicked>[] = [];
  for (const e of allEntries) {
    if (e.kind !== "status" || !inWindow(e.createdAt)) continue;
    const parsed = parseWaveTransition(e.body);
    if (!parsed || parsed.to !== "done") continue;
    const taskWaves = allWaves.filter((w) => w.taskId === e.taskId);
    const wave = taskWaves.find((w) => waveTransitionMatches(parsed, w)) ?? null;
    wavesTicked.push({
      taskId: e.taskId,
      taskTitle: titles.get(e.taskId) ?? "Task",
      waveId: wave?.id ?? null,
      position: parsed.position,
      waveTitle: wave?.title ?? parsed.title,
      entryId: e.id,
      at: e.createdAt.toISOString(),
    });
  }
  wavesTicked.sort((a, b) => a.at.localeCompare(b.at));

  const statusChanges: z.infer<typeof diffStatusChange>[] = [];
  for (const task of taskRows) {
    const taskWaves = allWaves.filter((w) => w.taskId === task.id);
    const taskEntries = allEntries
      .filter((e) => e.taskId === task.id)
      .sort((a, b) => a.id - b.id);
    if (task.createdAt.getTime() > to.getTime()) continue;
    const atFrom = computeTaskAtTime(task, taskWaves, taskEntries, from);
    const atTo = computeTaskAtTime(task, taskWaves, taskEntries, to);
    if (atFrom.taskStatus !== atTo.taskStatus) {
      const evidence = taskEntries
        .filter((e) => inWindow(e.createdAt) && e.kind === "status")
        .map((e) => e.id)
        .slice(0, 10);
      // If no status entry in window, cite the last entries at each bound.
      const ev = evidence.length > 0 ? evidence : [atFrom.lastEntry?.id, atTo.lastEntry?.id].filter((v): v is number => typeof v === "number");
      statusChanges.push({
        taskId: task.id,
        taskTitle: task.title,
        fromStatus: atFrom.taskStatus,
        toStatus: atTo.taskStatus,
        evidenceEntryIds: ev,
      });
    }
  }

  const perTaskMap = new Map<number, { count: number; entryIds: number[] }>();
  for (const e of allEntries) {
    if (!inWindow(e.createdAt)) continue;
    const cur = perTaskMap.get(e.taskId) ?? { count: 0, entryIds: [] };
    cur.count += 1;
    if (cur.entryIds.length < 50) cur.entryIds.push(e.id);
    perTaskMap.set(e.taskId, cur);
  }
  const entriesAddedPerTask: z.infer<typeof diffEntriesPerTask>[] = [...perTaskMap.entries()]
    .map(([taskId, v]) => ({ taskId, taskTitle: titles.get(taskId) ?? "Task", count: v.count, entryIds: v.entryIds }))
    .sort((a, b) => b.count - a.count);

  const toolCallItems: z.infer<typeof diffToolCallItem>[] = [];
  let toolCallsCompleted = 0;
  let toolCallsFailed = 0;
  for (const e of allEntries) {
    if (e.kind !== "tool_call") continue;
    if (e.toolStatus !== "ok" && e.toolStatus !== "error") continue;
    const when = e.completedAt ?? e.createdAt;
    if (!inWindow(when)) continue;
    if (e.toolStatus === "ok") toolCallsCompleted += 1;
    else toolCallsFailed += 1;
    const raw = e.callSummary ?? e.body;
    toolCallItems.push({
      taskId: e.taskId,
      taskTitle: titles.get(e.taskId) ?? "Task",
      entryId: e.id,
      toolName: e.toolName,
      toolStatus: e.toolStatus,
      at: when.toISOString(),
      summary: raw.length > 220 ? `${raw.slice(0, 220)}…` : raw,
    });
  }
  toolCallItems.sort((a, b) => a.at.localeCompare(b.at));

  return {
    from: from.toISOString(),
    to: to.toISOString(),
    wavesTicked,
    statusChanges,
    entriesAddedPerTask,
    toolCallsCompleted,
    toolCallsFailed,
    toolCallItems,
    totalEntriesAdded: entriesAddedPerTask.reduce((s, r) => s + r.count, 0),
  };
}

const queryEvidence = z.object({
  entryId: z.number(),
  taskId: z.number(),
  taskTitle: z.string(),
  kind: entryKind,
  createdAt: z.string(),
  excerpt: z.string(),
});
type QueryEvidence = z.infer<typeof queryEvidence>;

const queryResponse = z.object({
  question: z.string(),
  intent: z.enum(["blocked", "landed_today", "failed_calls", "changed_since", "keyword_evidence"]),
  understood: z.boolean(),
  answer: z.string(),
  evidence: z.array(queryEvidence),
  range: z.object({ from: z.string(), to: z.string() }).nullable(),
  diff: fleetDiff.nullable(),
});
type QueryResponse = z.infer<typeof queryResponse>;

function excerptOf(text: string, max = 240): string {
  const clean = text.replace(/\s+/g, " ").trim();
  return clean.length > max ? `${clean.slice(0, max)}…` : clean;
}

function startOfLocalDay(d: Date): Date {
  const copy = new Date(d);
  copy.setHours(0, 0, 0, 0);
  return copy;
}

function parseSincePhrase(q: string, now: Date): Date | null {
  if (q.includes("last week") || q.includes("past week")) return new Date(now.getTime() - 7 * 86400000);
  if (q.includes("yesterday")) {
    const y = startOfLocalDay(now);
    y.setDate(y.getDate() - 1);
    return y;
  }
  if (q.includes("last 24 hours") || q.includes("last day")) return new Date(now.getTime() - 86400000);
  if (q.includes("last hour")) return new Date(now.getTime() - 3600000);
  if (q.includes("today")) return startOfLocalDay(now);
  if (q.includes("this week")) {
    const s = startOfLocalDay(now);
    s.setDate(s.getDate() - 7);
    return s;
  }
  return null;
}

// — Anomaly detection + dependency graph (Wave 10) ————————————————————————
// Both computed at read time from the entry log and task records; nothing
// is stored and no statistics are fabricated. Every anomaly and every
// graph edge carries the entry ids that evidence it.

const anomalyType = z.enum([
  "failing_call_type",
  "velocity_halving",
  "error_rate_spike",
  "long_running_call",
]);
type AnomalyType = z.infer<typeof anomalyType>;

const anomalyEvidence = z.object({
  entryId: z.number(),
  taskId: z.number(),
  taskTitle: z.string(),
});
type AnomalyEvidence = z.infer<typeof anomalyEvidence>;

const anomalyMetrics = z.object({
  totalCalls: z.number().nullable(),
  errorCalls: z.number().nullable(),
  errorRate: z.number().nullable(),
  windowErrorRate: z.number().nullable(),
  allTimeErrorRate: z.number().nullable(),
  spikePoints: z.number().nullable(),
  recentEntries: z.number().nullable(),
  priorEntries: z.number().nullable(),
  recentRatePerDay: z.number().nullable(),
  priorRatePerDay: z.number().nullable(),
  ageMinutes: z.number().nullable(),
  thresholdMinutes: z.number().nullable(),
  medianDurationMs: z.number().nullable(),
});
type AnomalyMetrics = z.infer<typeof anomalyMetrics>;

const emptyMetrics = (): AnomalyMetrics => ({
  totalCalls: null,
  errorCalls: null,
  errorRate: null,
  windowErrorRate: null,
  allTimeErrorRate: null,
  spikePoints: null,
  recentEntries: null,
  priorEntries: null,
  recentRatePerDay: null,
  priorRatePerDay: null,
  ageMinutes: null,
  thresholdMinutes: null,
  medianDurationMs: null,
});

const anomalyOut = z.object({
  id: z.string(),
  type: anomalyType,
  scope: z.enum(["task", "fleet"]),
  taskId: z.number().nullable(),
  taskTitle: z.string().nullable(),
  toolName: z.string().nullable(),
  summary: z.string(),
  metrics: anomalyMetrics,
  evidenceEntryIds: z.array(z.number()),
  evidence: z.array(anomalyEvidence),
});
type AnomalyOut = z.infer<typeof anomalyOut>;

const anomaliesResponse = z.object({
  generatedAt: z.string(),
  anomalies: z.array(anomalyOut),
  counts: z.object({
    total: z.number(),
    failing_call_type: z.number(),
    velocity_halving: z.number(),
    error_rate_spike: z.number(),
    long_running_call: z.number(),
  }),
});
type AnomaliesResponse = z.infer<typeof anomaliesResponse>;

function medianOf(values: number[]): number | null {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) return sorted[mid] ?? null;
  const a = sorted[mid - 1];
  const b = sorted[mid];
  if (a === undefined || b === undefined) return null;
  return Math.round((a + b) / 2);
}

function computeAnomalies(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date,
  filterTaskId?: number,
): AnomaliesResponse {
  const titles = new Map(taskRows.map((t) => [t.id, t.title]));
  const anomalies: AnomalyOut[] = [];
  const push = (a: AnomalyOut) => {
    if (filterTaskId !== undefined && a.scope === "task" && a.taskId !== filterTaskId) return;
    if (filterTaskId !== undefined && a.scope === "fleet") {
      // Fleet anomalies stay visible in a per-task view only when some of
      // their evidence belongs to that task.
      if (!a.evidence.some((e) => e.taskId === filterTaskId)) return;
    }
    anomalies.push(a);
  };
  const evOf = (rows: EntryRow[]): AnomalyEvidence[] =>
    rows.map((e) => ({ entryId: e.id, taskId: e.taskId, taskTitle: titles.get(e.taskId) ?? "Task" }));

  const completedCalls = entryRows.filter(
    (e) => e.kind === "tool_call" && (e.toolStatus === "ok" || e.toolStatus === "error"),
  );

  // (a) Failing call types — per task and fleet-wide. Last 20 completed
  // calls for the toolName; flag at >=25% errors with at least 4 calls.
  const checkFailing = (scope: "task" | "fleet", taskId: number | null, toolName: string, calls: EntryRow[]) => {
    const last20 = [...calls].sort((a, b) => b.id - a.id).slice(0, 20);
    if (last20.length < 4) return;
    const errors = last20.filter((e) => e.toolStatus === "error").length;
    const rate = errors / last20.length;
    if (rate < 0.25) return;
    const ordered = [...last20].sort((a, b) => a.id - b.id);
    const taskTitle = taskId !== null ? (titles.get(taskId) ?? "Task") : null;
    push({
      id: `failing_call_type:${scope}:${taskId ?? "fleet"}:${toolName}`,
      type: "failing_call_type",
      scope,
      taskId,
      taskTitle,
      toolName,
      summary:
        scope === "fleet"
          ? `Fleet-wide, “${toolName}” failed ${errors} of its last ${last20.length} calls (${(rate * 100).toFixed(1)}% error rate, threshold 25%).`
          : `In “${taskTitle ?? "Task"}”, “${toolName}” failed ${errors} of its last ${last20.length} calls (${(rate * 100).toFixed(1)}% error rate, threshold 25%).`,
      metrics: { ...emptyMetrics(), totalCalls: last20.length, errorCalls: errors, errorRate: Math.round(rate * 10000) / 10000 },
      evidenceEntryIds: ordered.map((e) => e.id),
      evidence: evOf(ordered),
    });
  };
  const byTaskTool = new Map<string, EntryRow[]>();
  const byFleetTool = new Map<string, EntryRow[]>();
  for (const e of completedCalls) {
    const tool = e.toolName ?? "tool";
    const tk = `${e.taskId}::${tool}`;
    const arr = byTaskTool.get(tk) ?? [];
    arr.push(e);
    byTaskTool.set(tk, arr);
    const farr = byFleetTool.get(tool) ?? [];
    farr.push(e);
    byFleetTool.set(tool, farr);
  }
  for (const [key, calls] of byTaskTool) {
    const sep = key.indexOf("::");
    const taskId = Number(key.slice(0, sep));
    const tool = key.slice(sep + 2);
    checkFailing("task", taskId, tool, calls);
  }
  for (const [tool, calls] of byFleetTool) checkFailing("fleet", null, tool, calls);

  const DAY = 86400000;
  const recentStart = now.getTime() - DAY;
  const priorStart = now.getTime() - 2 * DAY;

  for (const task of taskRows) {
    const taskEntries = entryRows.filter((e) => e.taskId === task.id);
    const taskWaves = waveRows.filter((w) => w.taskId === task.id);
    const d = deriveStatus(task, taskWaves);

    // (b) Velocity halving — running tasks only, both windows must have data.
    if (d.status === "running") {
      const recent = taskEntries.filter((e) => e.createdAt.getTime() > recentStart && e.createdAt.getTime() <= now.getTime());
      const prior = taskEntries.filter((e) => e.createdAt.getTime() > priorStart && e.createdAt.getTime() <= recentStart);
      if (recent.length > 0 && prior.length > 0) {
        const recentRate = recent.length; // entries per day over a 24h window
        const priorRate = prior.length;
        if (recentRate < priorRate / 2) {
          const evidenceRows = [...prior, ...recent].sort((a, b) => a.id - b.id);
          push({
            id: `velocity_halving:task:${task.id}`,
            type: "velocity_halving",
            scope: "task",
            taskId: task.id,
            taskTitle: task.title,
            toolName: null,
            summary: `“${task.title}” slowed from ${priorRate} entries/day (prior 24h) to ${recentRate} entries/day (last 24h) — less than half its prior rate while still running.`,
            metrics: { ...emptyMetrics(), recentEntries: recent.length, priorEntries: prior.length, recentRatePerDay: recentRate, priorRatePerDay: priorRate },
            evidenceEntryIds: evidenceRows.map((e) => e.id),
            evidence: evOf(evidenceRows),
          });
        }
      }
    }

    // (c) Error-rate spike — last 24h vs all-time, >=15 points, >=5 window calls.
    const taskCalls = completedCalls.filter((e) => e.taskId === task.id);
    if (taskCalls.length > 0) {
      const windowCalls = taskCalls.filter((e) => {
        const when = (e.completedAt ?? e.createdAt).getTime();
        return when > recentStart && when <= now.getTime();
      });
      if (windowCalls.length >= 5) {
        const windowErrors = windowCalls.filter((e) => e.toolStatus === "error").length;
        const allErrors = taskCalls.filter((e) => e.toolStatus === "error").length;
        const windowRate = windowErrors / windowCalls.length;
        const allRate = allErrors / taskCalls.length;
        const spike = windowRate - allRate;
        if (spike >= 0.15) {
          const ordered = [...windowCalls].sort((a, b) => a.id - b.id);
          push({
            id: `error_rate_spike:task:${task.id}`,
            type: "error_rate_spike",
            scope: "task",
            taskId: task.id,
            taskTitle: task.title,
            toolName: null,
            summary: `“${task.title}” error rate spiked to ${(windowRate * 100).toFixed(1)}% in the last 24h (${windowErrors} of ${windowCalls.length} calls) versus ${(allRate * 100).toFixed(1)}% all-time — a ${(spike * 100).toFixed(1)}-point rise (threshold 15 points).`,
            metrics: { ...emptyMetrics(), totalCalls: windowCalls.length, errorCalls: windowErrors, windowErrorRate: Math.round(windowRate * 10000) / 10000, allTimeErrorRate: Math.round(allRate * 10000) / 10000, spikePoints: Math.round(spike * 10000) / 100 },
            evidenceEntryIds: ordered.map((e) => e.id),
            evidence: evOf(ordered),
          });
        }
      }
    }

    // (d) Long-running calls — still running past 2x median (or 1h).
    // Zero durations are excluded (PR #135 review F-29): a one-shot
    // logToolCall stores durationMs 0 when none was supplied, which is
    // "no duration recorded", not a 0ms call — including them collapses
    // the median to 0 and flags every running call as long-running.
    const durations = taskCalls.map((e) => e.durationMs).filter((v): v is number => v !== null && v !== undefined && v > 0);
    const median = medianOf(durations);
    const thresholdMs = median !== null ? 2 * median : 3600000;
    const runningCalls = taskEntries.filter((e) => e.kind === "tool_call" && e.toolStatus === "running");
    for (const e of runningCalls) {
      const started = (e.startedAt ?? e.createdAt).getTime();
      const ageMs = now.getTime() - started;
      if (ageMs > thresholdMs) {
        push({
          id: `long_running_call:task:${task.id}:entry:${e.id}`,
          type: "long_running_call",
          scope: "task",
          taskId: task.id,
          taskTitle: task.title,
          toolName: e.toolName ?? "tool",
          summary:
            median !== null
              ? `“${e.toolName ?? "tool"}” (entry #${e.id}) in “${task.title}” has been running for ${Math.floor(ageMs / 60000)}m — past 2× the task's median completed-call duration (${median}ms, threshold ${Math.round(thresholdMs / 60000)}m).`
              : `“${e.toolName ?? "tool"}” (entry #${e.id}) in “${task.title}” has been running for ${Math.floor(ageMs / 60000)}m — past the 1h threshold (no completed-call median exists for this task).`,
          metrics: { ...emptyMetrics(), ageMinutes: Math.floor(ageMs / 60000), thresholdMinutes: Math.round((thresholdMs / 60000) * 10) / 10, medianDurationMs: median },
          evidenceEntryIds: [e.id],
          evidence: evOf([e]),
        });
      }
    }
  }

  const typeOrder: Record<AnomalyType, number> = { failing_call_type: 0, velocity_halving: 1, error_rate_spike: 2, long_running_call: 3 };
  anomalies.sort((a, b) => typeOrder[a.type] - typeOrder[b.type] || (a.taskTitle ?? "￿").localeCompare(b.taskTitle ?? "￿") || a.id.localeCompare(b.id));
  return {
    generatedAt: now.toISOString(),
    anomalies,
    counts: {
      total: anomalies.length,
      failing_call_type: anomalies.filter((a) => a.type === "failing_call_type").length,
      velocity_halving: anomalies.filter((a) => a.type === "velocity_halving").length,
      error_rate_spike: anomalies.filter((a) => a.type === "error_rate_spike").length,
      long_running_call: anomalies.filter((a) => a.type === "long_running_call").length,
    },
  };
}

const depNode = z.object({
  taskId: z.number(),
  title: z.string(),
  status: taskStatus,
  statusLine: z.string(),
});
type DepNode = z.infer<typeof depNode>;

const depEdge = z.object({
  fromTaskId: z.number(),
  fromTitle: z.string(),
  toTaskId: z.number(),
  toTitle: z.string(),
  evidenceEntryId: z.number().nullable(),
  evidenceTaskId: z.number(),
  excerpt: z.string(),
  source: z.enum(["entry", "task-prompt", "tracker-sync", "issue-reference"]),
});
type DepEdge = z.infer<typeof depEdge>;

const depImpact = z.object({
  blockedTaskId: z.number(),
  blockedTaskTitle: z.string(),
  impacted: z.array(z.object({ taskId: z.number(), title: z.string() })),
});
type DepImpact = z.infer<typeof depImpact>;

const dependencyGraphResponse = z.object({
  generatedAt: z.string(),
  nodes: z.array(depNode),
  edges: z.array(depEdge),
  impacts: z.array(depImpact),
});
type DependencyGraphResponse = z.infer<typeof dependencyGraphResponse>;

const DEP_PHRASES = [
  "waits on",
  "waiting on",
  "waiting for",
  "blocked on",
  "blocked by",
  "depends on",
  "dependent on",
  "requires completion of",
];

function excerptAround(text: string, needleLower: string): string {
  const lower = text.toLowerCase();
  const idx = needleLower ? lower.indexOf(needleLower) : -1;
  const clean = text.replace(/\s+/g, " ").trim();
  if (idx < 0) return clean.length > 240 ? `${clean.slice(0, 240)}…` : clean;
  const start = Math.max(0, idx - 60);
  const end = Math.min(text.length, idx + needleLower.length + 120);
  let out = text.slice(start, end).replace(/\s+/g, " ").trim();
  if (start > 0) out = `…${out}`;
  if (end < text.length) out = `${out}…`;
  return out;
}

function computeDependencyGraph(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  now: Date,
): DependencyGraphResponse {
  const nodes: DepNode[] = taskRows.map((t) => {
    const d = deriveStatus(t, waveRows.filter((w) => w.taskId === t.id));
    return { taskId: t.id, title: t.title, status: d.status, statusLine: d.statusLine };
  });
  const titleById = new Map(taskRows.map((t) => [t.id, t.title]));

  // Issue / page identifiers that map to a known task, from trackerSync.
  const issueToTask = new Map<string, number>();
  for (const t of taskRows) {
    const sync = normalizeTrackerSync(t.trackerSync);
    if (sync?.linear?.issueId) issueToTask.set(sync.linear.issueId.toLowerCase(), t.id);
    if (sync?.notion?.pageId) issueToTask.set(sync.notion.pageId.toLowerCase(), t.id);
  }
  // Also learn SPE-style ids mentioned in a task's own prompt/title context:
  // an id that appears in exactly one other task's trackerSync is already
  // covered above; ids with no owner map to nothing and create no edge.

  const edges: DepEdge[] = [];
  const seen = new Set<string>();
  const addEdge = (edge: DepEdge) => {
    const key = `${edge.fromTaskId}->${edge.toTaskId}:${edge.evidenceEntryId ?? "none"}`;
    if (seen.has(key)) return;
    if (edge.fromTaskId === edge.toTaskId) return;
    seen.add(key);
    edges.push(edge);
  };

  const hasDepPhrase = (lower: string) => DEP_PHRASES.some((p) => lower.includes(p));
  // Evidence must be local: a dependency phrase (or, in a status entry, the
  // word "blocked") within ~220 chars of the cross-reference itself. A
  // programme named in one paragraph and "blocked" in another paragraph of
  // a long receipt is not a blocking relationship.
  const hasNearbyEvidence = (lower: string, idx: number, len: number, kinds: string | null): boolean => {
    if (idx < 0) return false;
    const win = lower.slice(Math.max(0, idx - 220), Math.min(lower.length, idx + len + 220));
    if (DEP_PHRASES.some((p) => win.includes(p))) return true;
    if (kinds === "status" && win.includes("blocked")) return true;
    return false;
  };
  // Every occurrence is evidence-checked, not just the first (PR #135
  // review F-18): a bare first mention followed by a later mention in a
  // dependency/blocked context is still a dependency. The scan is
  // bounded (PR #135 review F-68): at most 64 occurrences per needle
  // per text — beyond that the text is a log dump, not a dependency
  // record, and the unbounded scan is quadratic in thread size.
  const anyOccurrenceEvidenced = (lower: string, needle: string, kinds: string | null): boolean => {
    let from = 0;
    let seen = 0;
    for (;;) {
      const idx = lower.indexOf(needle, from);
      if (idx < 0) return false;
      seen += 1;
      if (seen > 64) return false;
      if (hasNearbyEvidence(lower, idx, needle.length, kinds)) return true;
      from = idx + 1;
    }
  };

  for (const task of taskRows) {
    const taskEntries = entryRows.filter((e) => e.taskId === task.id).sort((a, b) => a.id - b.id);
    const promptEntry = taskEntries.find((e) => e.kind === "prompt");

    // Sources to scan: each entry (evidence = that entry), the task prompt
    // and uplift (evidence = the prompt/uplift entry when one exists), and
    // the trackerSync record (evidence = null entry, source tracker-sync).
    const scans: { text: string; entryId: number | null; source: DepEdge["source"]; kinds: string | null }[] = [];
    // Bounded (PR #135 review F-68): only the most recent 2000 entries
    // of a task are dependency-scanned — cross-references that old are
    // history, and the scan cost must not grow with the whole log.
    for (const e of taskEntries.slice(-2000)) {
      scans.push({ text: `${e.body} ${e.callSummary ?? ""}`, entryId: e.id, source: "entry", kinds: e.kind });
    }
    scans.push({ text: task.prompt, entryId: promptEntry?.id ?? null, source: "task-prompt", kinds: null });
    if (task.upliftedPrompt) {
      const upliftEntry = taskEntries.find((e) => e.kind === "uplift");
      scans.push({ text: task.upliftedPrompt, entryId: upliftEntry?.id ?? promptEntry?.id ?? null, source: "task-prompt", kinds: null });
    }
    const sync = normalizeTrackerSync(task.trackerSync);
    if (sync) {
      const syncText = [sync.note, sync.linear?.issueId ?? "", sync.linear?.status ?? "", sync.notion?.title ?? ""].join(" ");
      scans.push({ text: syncText, entryId: null, source: "tracker-sync", kinds: null });
    }

    for (const scan of scans) {
      const lower = scan.text.toLowerCase();
      const depPhrase = hasDepPhrase(lower);
      // Title cross-references: another task's title named alongside a
      // dependency phrase, or named in a blocked/status context.
      for (const other of taskRows) {
        if (other.id === task.id) continue;
        const otherLower = other.title.toLowerCase();
        if (otherLower.length < 3) continue;
        if (!lower.includes(otherLower)) continue;
        const evidenced =
          anyOccurrenceEvidenced(lower, otherLower, scan.kinds) ||
          (scan.source === "tracker-sync" && depPhrase);
        if (!evidenced) continue;
        addEdge({
          fromTaskId: task.id,
          fromTitle: task.title,
          toTaskId: other.id,
          toTitle: other.title,
          evidenceEntryId: scan.entryId,
          evidenceTaskId: task.id,
          excerpt: excerptAround(scan.text, otherLower),
          source: scan.source,
        });
      }
      // Issue references: text naming another task's known Linear issue id
      // (e.g. SPE-123) in a dependency or blocked context — a bare mention
      // in a sync report or receipt is a cross-reference, not a blocking
      // relationship, and creates no edge.
      for (const [issueLower, ownerId] of issueToTask) {
        if (ownerId === task.id) continue;
        if (!lower.includes(issueLower)) continue;
        const evidenced =
          anyOccurrenceEvidenced(lower, issueLower, scan.kinds) ||
          (scan.source === "tracker-sync" && depPhrase);
        if (!evidenced) continue;
        addEdge({
          fromTaskId: task.id,
          fromTitle: task.title,
          toTaskId: ownerId,
          toTitle: titleById.get(ownerId) ?? "Task",
          evidenceEntryId: scan.entryId,
          evidenceTaskId: task.id,
          excerpt: excerptAround(scan.text, issueLower),
          source: scan.source === "entry" ? "issue-reference" : scan.source,
        });
      }
    }
  }

  edges.sort((a, b) => a.fromTaskId - b.fromTaskId || a.toTaskId - b.toTaskId || (a.evidenceEntryId ?? 0) - (b.evidenceEntryId ?? 0));

  // Downstream impact: for each blocked task, every task that transitively
  // depends on it (following edges in reverse).
  const dependentsOf = new Map<number, number[]>();
  for (const e of edges) {
    const arr = dependentsOf.get(e.toTaskId) ?? [];
    if (!arr.includes(e.fromTaskId)) arr.push(e.fromTaskId);
    dependentsOf.set(e.toTaskId, arr);
  }
  const impacts: DepImpact[] = [];
  for (const node of nodes) {
    if (node.status !== "blocked") continue;
    const visited = new Set<number>();
    const queue: number[] = [...(dependentsOf.get(node.taskId) ?? [])];
    while (queue.length > 0) {
      const cur = queue.shift();
      if (cur === undefined || visited.has(cur) || cur === node.taskId) continue;
      visited.add(cur);
      for (const nxt of dependentsOf.get(cur) ?? []) if (!visited.has(nxt)) queue.push(nxt);
    }
    impacts.push({
      blockedTaskId: node.taskId,
      blockedTaskTitle: node.title,
      impacted: [...visited]
        .map((id) => ({ taskId: id, title: titleById.get(id) ?? "Task" }))
        .sort((a, b) => a.title.localeCompare(b.title)),
    });
  }

  return { generatedAt: now.toISOString(), nodes, edges, impacts };
}

// — In-Space lane actions + approval inbox (Wave 11) ———————————————————————
// dispatchLaneAction records an owner's instruction (pause / resume /
// nudge / rebrief) on a task's thread as a lane_action entry. The Space
// cannot message other chats directly, so every dispatch body says plainly
// that the instruction is queued for the owning lane to pick up via the
// reconcile/sentinel path — never that it was delivered. Pause and resume
// also move the task's manual status in this Space (pause → waiting;
// resume clears a manual waiting status back to the wave-derived status,
// but only when the task is not blocked — against a blocked task the
// resume is recorded as queued pending the block clearing).
//
// The approval inbox holds stored approvals (the approvals table) plus
// derived, read-only items: a blocked task whose latest status entry reads
// as awaiting an owner decision is surfaced as a pending approval so the
// inbox is useful before anyone calls raiseApproval. Derived items have no
// stored row and no id, and resolveApproval refuses them — they clear by
// raising a stored approval for the task or through the owning lane's
// normal path.

const laneActionType = z.enum(["pause", "resume", "nudge", "rebrief"]);

const approvalOption = z.object({
  label: z.string(),
  consequence: z.string(),
});
type ApprovalOptionOut = z.infer<typeof approvalOption>;

const approvalOut = z.object({
  // Null for derived items: they have no stored row.
  id: z.number().nullable(),
  source: z.enum(["stored", "derived"]),
  taskId: z.number(),
  taskTitle: z.string(),
  question: z.string(),
  options: z.array(approvalOption),
  recommendedOption: z.number().nullable(),
  context: z.string(),
  status: z.enum(["pending", "resolved"]),
  chosenOption: z.string().nullable(),
  chosenOptionIndex: z.number().nullable(),
  resolutionNote: z.string().nullable(),
  resolutionEntryId: z.number().nullable(),
  createdAt: z.string(),
  resolvedAt: z.string().nullable(),
});
type ApprovalOut = z.infer<typeof approvalOut>;

type ApprovalRow = typeof schema.approvals.$inferSelect;

function toApprovalOut(row: ApprovalRow, taskTitle: string): ApprovalOut {
  const options: ApprovalOptionOut[] = Array.isArray(row.options)
    ? row.options.map((o) => ({
        label: typeof o?.label === "string" ? o.label : "",
        consequence: typeof o?.consequence === "string" ? o.consequence : "",
      }))
    : [];
  return {
    id: row.id,
    source: "stored",
    taskId: row.taskId,
    taskTitle,
    question: row.question,
    options,
    recommendedOption: row.recommendedOption,
    context: row.context,
    status: row.status,
    chosenOption: row.chosenOption,
    chosenOptionIndex: row.chosenOptionIndex,
    resolutionNote: row.resolutionNote,
    resolutionEntryId: row.resolutionEntryId,
    createdAt: row.createdAt.toISOString(),
    resolvedAt: row.resolvedAt ? row.resolvedAt.toISOString() : null,
  };
}

// Phrases that mark a block/status entry as waiting on the owner rather
// than on the lane. Matched case-insensitively against the task's latest
// status entry (falling back to its latest entry of any kind).
const OWNER_DECISION_PHRASES = [
  "awaiting owner",
  "owner decision",
  "owner ruling",
  "owner approval",
  "awaiting your decision",
  "awaiting decision",
  "needs your decision",
  "decision needed",
  "awaiting approval",
  "needs approval",
  "awaiting input",
  "your call",
  "hitl",
];

function readsAsAwaitingOwnerDecision(body: string): boolean {
  const lower = body.toLowerCase();
  return OWNER_DECISION_PHRASES.some((p) => lower.includes(p));
}

// The entry that makes a blocked task read as awaiting an owner decision:
// its latest status entry (falling back to its latest entry of any kind),
// when that entry's body carries an owner-decision phrase. Null when the
// task is not blocked or its latest record does not read that way. Shared
// by the approval inbox (deriveApprovals) and the fleet digest (Wave 13),
// so both cite the same evidence entry.
function ownerDecisionCandidate(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
): EntryRow | null {
  const status = deriveStatus(
    task,
    waveRows.filter((w) => w.taskId === task.id),
  ).status;
  if (status !== "blocked") return null;
  const taskEntries = entryRows
    .filter((e) => e.taskId === task.id)
    .sort((a, b) => a.id - b.id);
  const statusEntries = taskEntries.filter((e) => e.kind === "status");
  const candidate =
    statusEntries[statusEntries.length - 1] ?? taskEntries[taskEntries.length - 1];
  if (!candidate || !readsAsAwaitingOwnerDecision(candidate.body)) return null;
  return candidate;
}

function deriveApprovals(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
): ApprovalOut[] {
  const derived: ApprovalOut[] = [];
  for (const task of taskRows) {
    const candidate = ownerDecisionCandidate(task, waveRows, entryRows);
    if (!candidate) continue;
    derived.push({
      id: null,
      source: "derived",
      taskId: task.id,
      taskTitle: task.title,
      question: candidate.body,
      options: [],
      recommendedOption: null,
      context:
        "Derived from this blocked task's latest status entry, which reads as awaiting an owner decision. This is not a stored approval: it clears by raising a stored approval for the task, or through the owning lane's normal path.",
      status: "pending",
      chosenOption: null,
      chosenOptionIndex: null,
      resolutionNote: null,
      resolutionEntryId: null,
      createdAt: candidate.createdAt.toISOString(),
      resolvedAt: null,
    });
  }
  return derived;
}

// — What-if simulation + budgets / circuit breakers (Wave 12) ————————————
// simulateScenario is read-only: nothing is stored and no entries are
// created. Velocity and ETA come from the exact getFleetHealth computation
// (computeFleetHealthRow), so a simulation can never disagree with the
// fleet view. Downstream effects follow ONLY the evidenced edges from
// computeDependencyGraph — a dependent's ETA shifts by the same total
// delay; where no evidenced edge exists, the response says so plainly and
// reports only the task's own shift. Every ETA is an estimate and carries
// its basis (the velocity window) with it.
//
// Budgets are the one stored piece: one row per task in the budgets table.
// Usage is computed at read time from the entry log — tool-call count,
// error rate over completed calls, and elapsed minutes since the budget
// was set — and the circuit breaker is evaluated inside getBudgets: usage
// strictly exceeding a set threshold reports state "tripped" with the
// breached metric. The breaker applies NO automatic status change.
// acknowledgeBudgetTrip only records the trip on the task thread as a
// lane_action-style dispatch entry stating that the owning lane is to
// pause and that this Space cannot itself stop another lane's work.

function velocityBasis(task: TaskRow, wavesDone: number, velocity: number, now: Date): {
  windowDays: number;
  basis: string;
} {
  const ageMs = Math.max(0, now.getTime() - task.createdAt.getTime());
  const ageDays = ageMs / 86400000;
  const effectiveDays = Math.max(ageDays, 1 / 24);
  const windowDays = Math.round(effectiveDays * 100) / 100;
  return {
    windowDays,
    basis:
      velocity > 0
        ? `Estimate basis: ${wavesDone} wave${wavesDone === 1 ? "" : "s"} completed over the velocity window — the task's whole lifetime from ${task.createdAt.toISOString()} to ${now.toISOString()} (${windowDays} days, with a 1-hour floor for brand-new tasks) — giving ${velocity} waves/day. Same computation as Fleet health.`
        : `Estimate basis: no waves have completed over the velocity window — the task's whole lifetime from ${task.createdAt.toISOString()} to ${now.toISOString()} (${windowDays} days, with a 1-hour floor for brand-new tasks) — so velocity is 0 waves/day and no ETA can be estimated. Same computation as Fleet health.`,
  };
}

const simulationDependent = z.object({
  taskId: z.number(),
  title: z.string(),
  status: taskStatus,
  wavesDone: z.number(),
  wavesTotal: z.number(),
  velocityPerDay: z.number(),
  velocityBasis: z.string(),
  etaDaysBefore: z.number().nullable(),
  etaDaysAfter: z.number().nullable(),
  etaDateBefore: z.string().nullable(),
  etaDateAfter: z.string().nullable(),
  delayDays: z.number(),
  evidenceEntryIds: z.array(z.number()),
});
type SimulationDependent = z.infer<typeof simulationDependent>;

const simulationResult = z.object({
  taskId: z.number(),
  title: z.string(),
  status: taskStatus,
  wavesDone: z.number(),
  wavesTotal: z.number(),
  wavesRemaining: z.number(),
  velocityPerDay: z.number(),
  velocityWindowDays: z.number(),
  velocityBasis: z.string(),
  etaDaysBefore: z.number().nullable(),
  etaDaysAfter: z.number().nullable(),
  etaDateBefore: z.string().nullable(),
  etaDateAfter: z.string().nullable(),
  pauseDays: z.number(),
  slipDays: z.number(),
  totalDelayDays: z.number(),
  hasEvidencedEdges: z.boolean(),
  downstreamNote: z.string(),
  downstream: z.array(simulationDependent),
  generatedAt: z.string(),
  isEstimate: z.literal(true),
});

const simulationResponse = z.object({ simulation: simulationResult });

const budgetMetric = z.enum(["maxCalls", "maxErrorRate", "maxDurationMinutes"]);
type BudgetMetric = z.infer<typeof budgetMetric>;

const budgetUsage = z.object({
  callCount: z.number(),
  completedCalls: z.number(),
  errorCalls: z.number(),
  errorRate: z.number().nullable(),
  elapsedMinutes: z.number(),
  elapsedBasis: z.string(),
  usageSince: z.string(),
});
type BudgetUsage = z.infer<typeof budgetUsage>;

const budgetOut = z.object({
  id: z.number(),
  taskId: z.number(),
  taskTitle: z.string(),
  maxCalls: z.number().nullable(),
  maxErrorRate: z.number().nullable(),
  maxDurationMinutes: z.number().nullable(),
  createdAt: z.string(),
  updatedAt: z.string(),
  usage: budgetUsage,
  state: z.enum(["within", "tripped"]),
  breachedMetric: budgetMetric.nullable(),
  breachedMetrics: z.array(budgetMetric),
  breachedDetail: z.string().nullable(),
});
type BudgetOut = z.infer<typeof budgetOut>;

type BudgetRow = typeof schema.budgets.$inferSelect;

function computeBudgetOut(
  budget: BudgetRow,
  task: TaskRow,
  entryRows: EntryRow[],
  now: Date = new Date(),
): BudgetOut {
  const calls = entryRows.filter((e) => e.kind === "tool_call");
  const callCount = calls.length;
  const errorCalls = calls.filter((e) => e.toolStatus === "error").length;
  const completedCalls = calls.filter(
    (e) => e.toolStatus === "ok" || e.toolStatus === "error",
  ).length;
  const errorRate =
    completedCalls > 0 ? Math.round((errorCalls / completedCalls) * 10000) / 10000 : null;
  const elapsedMinutes = Math.max(
    0,
    Math.floor((now.getTime() - budget.createdAt.getTime()) / 60000),
  );
  const usage: BudgetUsage = {
    callCount,
    completedCalls,
    errorCalls,
    errorRate,
    elapsedMinutes,
    elapsedBasis: `Elapsed minutes are counted from when this budget was set (${budget.createdAt.toISOString()}); the task itself started ${task.createdAt.toISOString()}. Call count and error rate cover the task's whole entry log.`,
    usageSince: budget.createdAt.toISOString(),
  };
  const breaches: { metric: BudgetMetric; detail: string }[] = [];
  if (budget.maxCalls !== null && callCount > budget.maxCalls) {
    breaches.push({
      metric: "maxCalls",
      detail: `${callCount} tool calls exceeds the call budget of ${budget.maxCalls}`,
    });
  }
  if (budget.maxErrorRate !== null && errorRate !== null && errorRate > budget.maxErrorRate) {
    breaches.push({
      metric: "maxErrorRate",
      detail: `error rate ${(errorRate * 100).toFixed(1)}% (${errorCalls} of ${completedCalls} completed calls) exceeds the budget of ${(budget.maxErrorRate * 100).toFixed(1)}%`,
    });
  }
  if (budget.maxDurationMinutes !== null && elapsedMinutes > budget.maxDurationMinutes) {
    breaches.push({
      metric: "maxDurationMinutes",
      detail: `${elapsedMinutes} elapsed minutes since the budget was set exceeds the duration budget of ${budget.maxDurationMinutes} minutes`,
    });
  }
  const first = breaches[0];
  return {
    id: budget.id,
    taskId: budget.taskId,
    taskTitle: task.title,
    maxCalls: budget.maxCalls,
    maxErrorRate: budget.maxErrorRate,
    maxDurationMinutes: budget.maxDurationMinutes,
    createdAt: budget.createdAt.toISOString(),
    updatedAt: budget.updatedAt.toISOString(),
    usage,
    state: breaches.length > 0 ? "tripped" : "within",
    breachedMetric: first ? first.metric : null,
    breachedMetrics: breaches.map((b) => b.metric),
    breachedDetail: breaches.length > 0 ? breaches.map((b) => b.detail).join("; ") : null,
  };
}

const budgetsResponse = z.object({
  budgets: z.array(budgetOut),
  generatedAt: z.string(),
});
type BudgetsResponse = z.infer<typeof budgetsResponse>;

const setBudgetResponse = z.object({ budget: budgetOut });

const acknowledgeBudgetTripResponse = z.object({
  entryId: z.number(),
  budgetId: z.number(),
  taskId: z.number(),
  breachedMetric: budgetMetric.nullable(),
  breachedDetail: z.string().nullable(),
});
type AcknowledgeBudgetTripResponse = z.infer<typeof acknowledgeBudgetTripResponse>;

// — Fleet digest (Wave 13) ————————————————————————————————————————————————
// getFleetDigest computes a fleet briefing at read time; nothing is
// stored. The window is either the current Australia/Sydney calendar day
// ("today", the default) or the trailing 24 hours ("last24h"). Landed
// waves and status transitions come from the same computeFleetDiff the
// diff view uses, so the digest can never disagree with it — plus, for
// blocked/completed, the in-window transition entries themselves
// (enteredStatusesInWindow, F-105), which catch a task that entered a
// status and cleared it again inside the window. Needs-you
// items are the pending stored approvals plus the same derived
// owner-decision items the approval inbox surfaces (via
// ownerDecisionCandidate), each citing its evidence entry ids.
// recordDigest appends that briefing to one task's thread as a note
// entry: it is how a scheduled briefing lands here — the scheduling
// itself lives in the coordinator's cron outside this Space, and the
// recorded entry says exactly that rather than claiming an in-Space
// scheduler exists.

const digestPeriod = z.enum(["today", "last24h"]);
type DigestPeriod = z.infer<typeof digestPeriod>;

// The UTC offset of Australia/Sydney at an instant, derived from Intl
// formatting (Sydney is UTC+10, or UTC+11 during daylight saving).
function sydneyOffsetMs(at: Date): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "Australia/Sydney",
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(at);
  const get = (type: string) =>
    Number(parts.find((p) => p.type === type)?.value ?? "0");
  const asUTC = Date.UTC(
    get("year"),
    get("month") - 1,
    get("day"),
    get("hour"),
    get("minute"),
    get("second"),
  );
  return asUTC - Math.floor(at.getTime() / 1000) * 1000;
}

// Midnight at the start of the Australia/Sydney calendar day containing
// `now`, as a UTC instant. The offset is re-derived at the corrected
// guess so a daylight-saving transition on that date is handled.
function startOfSydneyDay(now: Date): Date {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "Australia/Sydney",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);
  const get = (type: string) =>
    Number(parts.find((p) => p.type === type)?.value ?? "0");
  const utcMidnight = Date.UTC(get("year"), get("month") - 1, get("day"));
  let start = utcMidnight - sydneyOffsetMs(new Date(utcMidnight));
  start = utcMidnight - sydneyOffsetMs(new Date(start));
  return new Date(start);
}

const digestLandedItem = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  waveId: z.number().nullable(),
  position: z.number(),
  waveTitle: z.string(),
  entryId: z.number(),
  at: z.string(),
});
type DigestLandedItem = z.infer<typeof digestLandedItem>;

const digestBlockedItem = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  excerpt: z.string(),
  evidenceEntryIds: z.array(z.number()),
  enteredAt: z.string().nullable(),
  blockAgeMinutes: z.number().nullable(),
});
type DigestBlockedItem = z.infer<typeof digestBlockedItem>;

const digestNeedsYouItem = z.object({
  source: z.enum(["stored", "derived"]),
  approvalId: z.number().nullable(),
  taskId: z.number(),
  taskTitle: z.string(),
  question: z.string(),
  createdAt: z.string(),
  evidenceEntryIds: z.array(z.number()),
});
type DigestNeedsYouItem = z.infer<typeof digestNeedsYouItem>;

const digestCompletedItem = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  evidenceEntryIds: z.array(z.number()),
});
type DigestCompletedItem = z.infer<typeof digestCompletedItem>;

const fleetDigest = z.object({
  period: digestPeriod,
  from: z.string(),
  to: z.string(),
  generatedAt: z.string(),
  summaryLine: z.string(),
  counts: z.object({
    total: z.number(),
    waiting: z.number(),
    running: z.number(),
    blocked: z.number(),
    done: z.number(),
  }),
  landed: z.array(digestLandedItem),
  blocked: z.array(digestBlockedItem),
  needsYou: z.object({
    storedCount: z.number(),
    derivedCount: z.number(),
    total: z.number(),
    items: z.array(digestNeedsYouItem),
  }),
  completed: z.array(digestCompletedItem),
});
type FleetDigest = z.infer<typeof fleetDigest>;

// Entered-blocked / entered-done inside a window, derived from the
// transition entries themselves (PR #135 follow-up F-105): for each
// status entry in the window, replay the task's status immediately
// before and immediately after that entry and record the entries
// where the status flips INTO blocked / done. Endpoint-only
// comparison misses a task that entered blocked or completed and
// cleared again inside the window.
//
// Round 2 (F-3/F-13): the replays are bounded by ENTRY ID inside
// computeTaskAtTime itself (throughEntryId), not merely by passing a
// pre-truncated array into a function that then re-filters by
// timestamp — the old composition's comment claimed same-millisecond
// neighbours could not leak, but computeTaskAtTime's internal
// `createdAt <= at` filter was the actual bound, and it is not an
// entry bound. The step construction is the pure buildEnteredStatusSteps
// in ./logic, and the caller hands in ONLY this task's entries (the
// fleet log is grouped by task once in computeFleetDigest), so a
// digest poll costs one pass over the log plus two replays per
// in-window status entry of each task — no per-task full-log scans.
function enteredStatusesInWindow(
  task: TaskRow,
  waveRows: WaveRow[],
  taskEntries: EntryRow[],
  from: Date,
  to: Date,
): { blocked: EntryRow[]; done: EntryRow[] } {
  const steps = buildEnteredStatusSteps(taskEntries, from, to, (throughEntryId, at) =>
    computeTaskAtTime(task, waveRows, taskEntries, at, throughEntryId).taskStatus,
  );
  const entered = findEnteredStatuses(steps);
  const byId = new Map(taskEntries.map((e) => [e.id, e]));
  const pick = (ids: number[]) =>
    ids
      .map((id) => byId.get(id))
      .filter((e): e is EntryRow => e !== undefined);
  return { blocked: pick(entered.blockedEntryIds), done: pick(entered.doneEntryIds) };
}

function computeFleetDigest(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  approvalRows: ApprovalRow[],
  period: DigestPeriod,
  now: Date,
): FleetDigest {
  const from =
    period === "today"
      ? startOfSydneyDay(now)
      : new Date(now.getTime() - 24 * 3600 * 1000);
  const to = now;
  const inWindow = (d: Date) =>
    d.getTime() > from.getTime() && d.getTime() <= to.getTime();
  const titles = new Map(taskRows.map((t) => [t.id, t.title]));

  const diff = computeFleetDiff(taskRows, waveRows, entryRows, from, to);
  const landed: DigestLandedItem[] = diff.wavesTicked.map((w) => ({
    taskId: w.taskId,
    taskTitle: w.taskTitle,
    waveId: w.waveId,
    position: w.position,
    waveTitle: w.waveTitle,
    entryId: w.entryId,
    at: w.at,
  }));

  const blocked: DigestBlockedItem[] = [];
  for (const change of diff.statusChanges) {
    if (change.toStatus !== "blocked") continue;
    const taskEntries = entryRows
      .filter((e) => e.taskId === change.taskId)
      .sort((a, b) => a.id - b.id);
    const mentionsBlocked = (e: EntryRow) =>
      e.kind === "status" && e.body.toLowerCase().includes("blocked");
    const inWindowBlocked = taskEntries.filter(
      (e) => mentionsBlocked(e) && inWindow(e.createdAt),
    );
    const latestBlockedAny = [...taskEntries].reverse().find(mentionsBlocked);
    const blockEntry =
      inWindowBlocked[inWindowBlocked.length - 1] ?? latestBlockedAny ?? null;
    const evidence = new Set<number>(change.evidenceEntryIds);
    if (blockEntry) evidence.add(blockEntry.id);
    blocked.push({
      taskId: change.taskId,
      taskTitle: change.taskTitle,
      excerpt: blockEntry
        ? excerptOf(blockEntry.body, 240)
        : "No block record found in the thread.",
      evidenceEntryIds: [...evidence],
      enteredAt:
        blockEntry && inWindow(blockEntry.createdAt)
          ? blockEntry.createdAt.toISOString()
          : null,
      blockAgeMinutes: blockEntry
        ? Math.max(
            0,
            Math.floor((now.getTime() - blockEntry.createdAt.getTime()) / 60000),
          )
        : null,
    });
  }

  // F-105 merge: tasks that entered blocked / done inside the window
  // and cleared again before the endpoint leave no endpoint change, so
  // the diff-derived lists above miss them. The transition entries in
  // the window are the evidence — add any task they convict that the
  // endpoint lists do not already carry.
  // One pass over the fleet log, grouped by task (F-13): each task's
  // entered-in-window replay works on its own slice instead of
  // re-filtering the whole log per task.
  const entriesByTask = new Map<number, EntryRow[]>();
  for (const e of entryRows) {
    const list = entriesByTask.get(e.taskId);
    if (list) list.push(e);
    else entriesByTask.set(e.taskId, [e]);
  }
  const enteredByTask = new Map(
    taskRows.map((task) => [
      task.id,
      enteredStatusesInWindow(
        task,
        waveRows.filter((w) => w.taskId === task.id),
        entriesByTask.get(task.id) ?? [],
        from,
        to,
      ),
    ]),
  );
  const blockedTaskIds = new Set(blocked.map((b) => b.taskId));
  for (const task of taskRows) {
    const entered = enteredByTask.get(task.id);
    if (!entered || entered.blocked.length === 0 || blockedTaskIds.has(task.id)) {
      continue;
    }
    const blockEntry = entered.blocked[entered.blocked.length - 1];
    if (!blockEntry) continue;
    blocked.push({
      taskId: task.id,
      taskTitle: task.title,
      excerpt: excerptOf(blockEntry.body, 240),
      evidenceEntryIds: entered.blocked.map((e) => e.id),
      enteredAt: blockEntry.createdAt.toISOString(),
      blockAgeMinutes: Math.max(
        0,
        Math.floor((now.getTime() - blockEntry.createdAt.getTime()) / 60000),
      ),
    });
  }

  const completed: DigestCompletedItem[] = diff.statusChanges
    .filter((c) => c.toStatus === "done")
    .map((c) => ({
      taskId: c.taskId,
      taskTitle: c.taskTitle,
      evidenceEntryIds: c.evidenceEntryIds,
    }));
  const completedTaskIds = new Set(completed.map((c) => c.taskId));
  for (const task of taskRows) {
    const entered = enteredByTask.get(task.id);
    if (!entered || entered.done.length === 0 || completedTaskIds.has(task.id)) {
      continue;
    }
    completed.push({
      taskId: task.id,
      taskTitle: task.title,
      evidenceEntryIds: entered.done.map((e) => e.id),
    });
  }

  const needsYouItems: DigestNeedsYouItem[] = [];
  for (const row of approvalRows) {
    if (row.status !== "pending") continue;
    needsYouItems.push({
      source: "stored",
      approvalId: row.id,
      taskId: row.taskId,
      taskTitle: titles.get(row.taskId) ?? "Task",
      question: row.question,
      createdAt: row.createdAt.toISOString(),
      evidenceEntryIds: [],
    });
  }
  let derivedCount = 0;
  for (const task of taskRows) {
    const candidate = ownerDecisionCandidate(task, waveRows, entryRows);
    if (!candidate) continue;
    derivedCount += 1;
    needsYouItems.push({
      source: "derived",
      approvalId: null,
      taskId: task.id,
      taskTitle: task.title,
      question: candidate.body,
      createdAt: candidate.createdAt.toISOString(),
      evidenceEntryIds: [candidate.id],
    });
  }
  needsYouItems.sort((a, b) => b.createdAt.localeCompare(a.createdAt));
  const storedCount = needsYouItems.filter((i) => i.source === "stored").length;

  const counts = { total: taskRows.length, waiting: 0, running: 0, blocked: 0, done: 0 };
  for (const task of taskRows) {
    const status = deriveStatus(
      task,
      waveRows.filter((w) => w.taskId === task.id),
    ).status;
    counts[status] += 1;
  }
  const summaryLine =
    `Fleet state: ${counts.total} task${counts.total === 1 ? "" : "s"} — ` +
    `${counts.running} running, ${counts.blocked} blocked, ${counts.waiting} waiting, ${counts.done} done.`;

  return {
    period,
    from: from.toISOString(),
    to: to.toISOString(),
    generatedAt: now.toISOString(),
    summaryLine,
    counts,
    landed,
    blocked,
    needsYou: {
      storedCount,
      derivedCount,
      total: needsYouItems.length,
      items: needsYouItems,
    },
    completed,
  };
}

// The plain-text briefing recordDigest appends to a task thread. Every
// section is present even when empty, and every item carries the entry
// ids (or stored approval id) that evidence it.
function formatDigestBody(digest: FleetDigest): string {
  const periodLabel =
    digest.period === "today"
      ? "today (Australia/Sydney day)"
      : "the last 24 hours";
  const lines: string[] = [
    `Fleet digest — ${periodLabel}`,
    "Recorded via recordDigest. This Space has no built-in scheduler: the coordinator's cron outside the Space calls recordDigest to land this briefing on the thread.",
    `Window: ${digest.from} → ${digest.to}`,
    "",
    digest.summaryLine,
    "",
    `Landed (${digest.landed.length}):`,
  ];
  if (digest.landed.length === 0) lines.push("- Nothing landed in this window.");
  for (const w of digest.landed) {
    lines.push(
      `- ${w.taskTitle} — Wave ${w.position} "${w.waveTitle}" ticked (entry #${w.entryId})`,
    );
  }
  lines.push("", `Blocked — entered blocked in this window (${digest.blocked.length}):`);
  if (digest.blocked.length === 0) lines.push("- No task entered blocked in this window.");
  for (const b of digest.blocked) {
    lines.push(
      `- ${b.taskTitle}: ${b.excerpt} (evidence entries ${b.evidenceEntryIds.map((id) => `#${id}`).join(", ") || "none recorded"})`,
    );
  }
  lines.push(
    "",
    `Needs you (${digest.needsYou.total} — ${digest.needsYou.storedCount} stored approval${digest.needsYou.storedCount === 1 ? "" : "s"}, ${digest.needsYou.derivedCount} derived):`,
  );
  if (digest.needsYou.items.length === 0) lines.push("- Nothing is waiting on a decision.");
  for (const item of digest.needsYou.items) {
    lines.push(
      item.source === "stored"
        ? `- [stored approval #${item.approvalId}] ${item.taskTitle}: ${item.question}`
        : `- [derived] ${item.taskTitle}: ${item.question} (entry ${item.evidenceEntryIds.map((id) => `#${id}`).join(", ")})`,
    );
  }
  lines.push("", `Completed (${digest.completed.length}):`);
  if (digest.completed.length === 0) lines.push("- No task completed in this window.");
  for (const c of digest.completed) {
    lines.push(
      `- ${c.taskTitle} (evidence entries ${c.evidenceEntryIds.map((id) => `#${id}`).join(", ") || "none recorded"})`,
    );
  }
  return lines.join("\n");
}

// — Independent verifier (Wave 14) ————————————————————————————————————————
// Samples 'done' claims across the fleet — waves marked done and tasks
// whose derived status is done — and checks whether the record supports
// each claim. A claim is supported when ANY of these holds:
//   (a) the task has a tool_call entry with toolStatus "ok" at or before
//       the entry that recorded the claim (the done status entry);
//   (b) an evidence item is attached to the done entry, or to any entry
//       of the claim's task;
//   (c) an update entry in the task cites a receipt / merge / PR reference
//       (body containing "PR #", "merged", "receipt", "exit 0", or a URL).
// The verifier only ever flags: it never marks anything down and never
// changes a status.

const verificationEvidenceRef = z.object({
  id: z.number(),
  entryId: z.number(),
  label: z.string(),
  url: z.string().nullable(),
});

const verificationClaim = z.object({
  claimType: z.enum(["wave", "task"]),
  taskId: z.number(),
  taskTitle: z.string(),
  waveId: z.number().nullable(),
  waveTitle: z.string().nullable(),
  label: z.string(),
  doneEntryId: z.number().nullable(),
  verdict: z.enum(["supported", "unsupported"]),
  supportingEntryIds: z.array(z.number()),
  supportingEvidenceIds: z.array(z.number()),
  supportingEvidence: z.array(verificationEvidenceRef),
  reason: z.string().nullable(),
});
type VerificationClaim = z.infer<typeof verificationClaim>;

const verificationReport = z.object({
  sampleSize: z.number(),
  totalClaims: z.number(),
  sampledClaims: z.number(),
  supportedCount: z.number(),
  unsupportedCount: z.number(),
  claims: z.array(verificationClaim),
  recordedEntryId: z.number().nullable(),
});
type VerificationReport = z.infer<typeof verificationReport>;

const CITATION_MARKERS = ["PR #", "merged", "receipt", "exit 0"];

function bodyCitesReference(body: string): boolean {
  if (/https?:\/\/\S+/.test(body)) return true;
  return CITATION_MARKERS.some((marker) => body.includes(marker));
}

type DoneClaim = {
  claimType: "wave" | "task";
  task: TaskRow;
  wave: WaveRow | null;
  doneEntry: EntryRow | null;
};

function collectDoneClaims(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
): DoneClaim[] {
  const claims: DoneClaim[] = [];
  const entriesByTask = new Map<number, EntryRow[]>();
  for (const e of entryRows) {
    const list = entriesByTask.get(e.taskId) ?? [];
    list.push(e);
    entriesByTask.set(e.taskId, list);
  }
  for (const task of taskRows) {
    const taskEntries = entriesByTask.get(task.id) ?? [];
    const taskWaves = waveRows.filter((w) => w.taskId === task.id);
    // Wave claims: the done entry is the latest status entry recording
    // this wave's transition to done (setWaveStatus writes exactly that).
    for (const wave of taskWaves) {
      if (wave.status !== "done") continue;
      const doneEntry =
        taskEntries
          .filter((e) => {
            if (e.kind !== "status") return false;
            const parsed = parseWaveTransition(e.body);
            return parsed !== null && parsed.to === "done" && waveTransitionMatches(parsed, wave);
          })
          .sort((a, b) => b.id - a.id)[0] ?? null;
      claims.push({ claimType: "wave", task, wave, doneEntry });
    }
    // Task claims: derived status done. The done entry is the manual
    // "Task status set to DONE" status entry when present, else the
    // latest wave-done status entry (the tick that completed the task).
    if (deriveStatus(task, taskWaves).status === "done") {
      const manualDone =
        taskEntries
          .filter(
            (e) =>
              e.kind === "status" &&
              // The canonical token, with or without the note suffix
              // setTaskStatus appends after it (PR #135 review F-28).
              (e.body === "Task status set to DONE" ||
                e.body.startsWith("Task status set to DONE — ")),
          )
          .sort((a, b) => b.id - a.id)[0] ?? null;
      const lastWaveDone =
        taskEntries
          .filter((e) => e.kind === "status" && e.body.endsWith("→ done"))
          .sort((a, b) => b.id - a.id)[0] ?? null;
      claims.push({ claimType: "task", task, wave: null, doneEntry: manualDone ?? lastWaveDone });
    }
  }
  // Most recent claims first (by done entry id, then claim id), so the
  // sample is deterministic and favours the freshest claims.
  const sortKey = (c: DoneClaim) =>
    c.doneEntry?.id ?? (c.claimType === "wave" ? c.wave?.id ?? 0 : c.task.id);
  return claims.sort((a, b) => sortKey(b) - sortKey(a));
}

function verifyClaim(
  claim: DoneClaim,
  taskEntries: EntryRow[],
  taskEvidence: EvidenceRow[],
): VerificationClaim {
  const cutoff = claim.doneEntry?.id ?? Number.MAX_SAFE_INTEGER;
  const supportingEntryIds: number[] = [];
  const supportingEvidenceIds: number[] = [];

  // Support must be tied to THIS claim (PR #135 review F-50), not to
  // anything that ever happened on the task. The claim's window opens
  // at the entry that started the claimed work: for a wave claim, the
  // wave's latest transition entry before the done entry (its move to
  // running); for a task claim, the previous wave's completion. Inside
  // the window, an entry supports the claim when it is the work record
  // of the claimed wave — for wave claims an out-of-window entry can
  // still support when it names the wave (title, [#id], or its
  // "Wave N —" tag). Unrelated historic calls, evidence pinned to
  // other work, and keyword updates from other waves support nothing.
  const wave = claim.wave;
  let windowStart = 0;
  if (claim.claimType === "wave" && wave) {
    // claimWindowStart (./logic) opens the window at the wave's latest
    // non-done transition entry — or, for waves created in the running
    // state, which have no such entry, at the wave's creation entry
    // (PR #135 follow-up F-104). Before that fix the window stayed at 0
    // for created-running waves and earlier waves' work supported them.
    windowStart = claimWindowStart(taskEntries, wave, cutoff);
  } else {
    for (const e of taskEntries) {
      if (e.kind !== "status" || e.id >= cutoff) continue;
      const parsed = parseWaveTransition(e.body);
      if (parsed && parsed.to === "done") windowStart = Math.max(windowStart, e.id);
    }
  }
  const mentionsClaimedWave = (e: EntryRow): boolean => {
    if (!wave) return false;
    const text = `${e.body} ${e.callSummary ?? ""}`;
    return (
      text.includes(`[#${wave.id}]`) ||
      text.includes(`Wave ${wave.position} —`) ||
      (wave.title.length > 0 && mentionsTitleExact(text, wave.title))
    );
  };
  const supportsClaim = (e: EntryRow): boolean => {
    if (e.id > cutoff) return false;
    if (e.id > windowStart) return true;
    return claim.claimType === "wave" && mentionsClaimedWave(e);
  };

  for (const e of taskEntries) {
    if (e.kind === "tool_call" && e.toolStatus === "ok" && supportsClaim(e)) {
      supportingEntryIds.push(e.id);
    }
  }
  // Evidence supports the claim when it is pinned to the done entry
  // itself or to an entry that supports the claim under the same rule.
  const supportingEntrySet = new Set(supportingEntryIds);
  for (const ev of taskEvidence) {
    const host = taskEntries.find((e) => e.id === ev.entryId);
    if (
      ev.entryId === claim.doneEntry?.id ||
      supportingEntrySet.has(ev.entryId) ||
      (host !== undefined && supportsClaim(host))
    ) {
      supportingEvidenceIds.push(ev.id);
    }
  }
  const supportingEvidence = taskEvidence
    .filter((ev) => supportingEvidenceIds.includes(ev.id))
    .slice(0, 25);
  for (const e of taskEntries) {
    if (e.kind === "update" && bodyCitesReference(e.body) && supportsClaim(e)) {
      if (!supportingEntryIds.includes(e.id)) supportingEntryIds.push(e.id);
    }
  }

  const supported = supportingEntryIds.length > 0 || supportingEvidenceIds.length > 0;
  const label =
    claim.claimType === "wave"
      ? `Wave ${claim.wave?.position ?? "?"} — ${claim.wave?.title ?? ""} (${claim.task.title})`
      : `Task done — ${claim.task.title}`;
  return {
    claimType: claim.claimType,
    taskId: claim.task.id,
    taskTitle: claim.task.title,
    waveId: claim.wave?.id ?? null,
    waveTitle: claim.wave?.title ?? null,
    label,
    doneEntryId: claim.doneEntry?.id ?? null,
    verdict: supported ? "supported" : "unsupported",
    supportingEntryIds: supportingEntryIds.slice(0, 25),
    supportingEvidenceIds: supportingEvidenceIds.slice(0, 25),
    // URLs pass the same read-side http(s) re-check as toEvidenceOut
    // (PR #135 review F-39): a stored javascript:/data: URL is never
    // handed to a renderer as an href.
    supportingEvidence: supportingEvidence.map((ev) => ({
      id: ev.id,
      entryId: ev.entryId,
      label: ev.label,
      url: ev.url !== null && isHttpUrlString(ev.url) ? ev.url : null,
    })),
    reason: supported
      ? null
      : "No supporting call, evidence, or citation found for this claim: no ok tool call in the claim's own work window (or naming the claimed wave), no evidence pinned to the done entry or to a supporting entry, and no update in the window citing a receipt, merge, or PR reference.",
  };
}

function formatVerificationBody(report: Omit<VerificationReport, "recordedEntryId">): string {
  const lines = [
    `Independent verification — sampled ${report.sampledClaims} of ${report.totalClaims} done claims across the fleet: ${report.supportedCount} supported, ${report.unsupportedCount} UNSUPPORTED.`,
    "The verifier flags only — it never marks anything down or changes a status.",
  ];
  const unsupported = report.claims.filter((c) => c.verdict === "unsupported");
  if (unsupported.length > 0) {
    lines.push("", "Unsupported claims:");
    for (const c of unsupported.slice(0, 50)) {
      lines.push(`- ${c.label} — ${c.reason ?? "no supporting record found"}`);
    }
    if (unsupported.length > 50) {
      lines.push(`…and ${unsupported.length - 50} more (see the Verify panel for the full list).`);
    }
  }
  return lines.join("\n");
}

// — Decision log + regression watch (Wave 15) ————————————————————————————
// Decisions are an append-only log of rulings: recordDecision appends a
// record, and resolveApproval appends one automatically (ruling = the
// chosen option, context = the approval question, decidedBy = "Ove",
// sourceEntryId = the thread entry the ruling was recorded on). There
// is deliberately no update or delete action for decisions.
//
// runProbe runs synthetic self-checks against the Space's own machinery
// and stores the result in the probes table:
//   (a) chain integrity — computeVerification over one chained task
//       (task 14 when it is chained, else the first chained task);
//   (b) action round-trip — the task count from the task list, the
//       fleet totals (getTelemetry's computation) and the fleet-health
//       row count must all agree;
//   (c) scaffold dry-check — at least one task carries waves and a
//       prompt (the recorded W2 scaffolding contract); creates nothing;
//   (d) data integrity — no task has more done waves than total waves,
//       no entry references a non-existent task, no wave references a
//       non-existent task.
// getProbeStatus derives the Space's health line from the LATEST probe
// only: "operational" when every check passed, "degraded" when any
// failed, and "no probe run yet" when no probe has ever run — the Space
// never claims health it has not measured.

const decisionOut = z.object({
  id: z.number(),
  taskId: z.number().nullable(),
  taskTitle: z.string().nullable(),
  ruling: z.string(),
  context: z.string(),
  decidedBy: z.string(),
  sourceEntryId: z.number().nullable(),
  createdAt: z.string(),
});
type DecisionOut = z.infer<typeof decisionOut>;

type DecisionRow = typeof schema.decisions.$inferSelect;

function toDecisionOut(row: DecisionRow, taskTitle: string | null): DecisionOut {
  return {
    id: row.id,
    taskId: row.taskId,
    taskTitle,
    ruling: row.ruling,
    context: row.context,
    decidedBy: row.decidedBy,
    sourceEntryId: row.sourceEntryId,
    createdAt: row.createdAt.toISOString(),
  };
}

const probeCheckId = z.enum([
  "chain_integrity",
  "action_roundtrip",
  "scaffold",
  "data_integrity",
]);

const probeCheck = z.object({
  id: probeCheckId,
  label: z.string(),
  passed: z.boolean(),
  evidence: z.string(),
});
type ProbeCheckOut = z.infer<typeof probeCheck>;

const probeOut = z.object({
  id: z.number(),
  checks: z.array(probeCheck),
  summary: z.string(),
  passedCount: z.number(),
  totalCount: z.number(),
  health: z.enum(["operational", "degraded"]),
  createdAt: z.string(),
});
type ProbeOut = z.infer<typeof probeOut>;

type ProbeRow = typeof schema.probes.$inferSelect;

function normalizeProbeChecks(value: unknown): ProbeCheckOut[] {
  if (!Array.isArray(value)) return [];
  const out: ProbeCheckOut[] = [];
  for (const item of value) {
    const parsed = probeCheck.safeParse(item);
    if (parsed.success) out.push(parsed.data);
  }
  return out;
}

function toProbeOut(row: ProbeRow): ProbeOut {
  return {
    id: row.id,
    checks: normalizeProbeChecks(row.checks),
    summary: row.summary,
    passedCount: row.passedCount,
    totalCount: row.totalCount,
    health: row.health,
    createdAt: row.createdAt.toISOString(),
  };
}

async function computeProbeChecks(ctx: Ctx): Promise<ProbeCheckOut[]> {
  const db = ctx.db<typeof schema>();
  const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
  const waveRows = await db.select().from(schema.waves);
  const entryRows = await db
    .select()
    .from(schema.threadEntries)
    .orderBy(asc(schema.threadEntries.id));
  const now = new Date();
  const checks: ProbeCheckOut[] = [];

  // (a) Chain integrity — verifyChain logic over one chained task.
  const chainedTasks = taskRows.filter((t) => t.chainGenesisEntryId !== null);
  const chainTarget =
    chainedTasks.find((t) => t.id === 14) ?? chainedTasks[0] ?? null;
  if (!chainTarget) {
    checks.push({
      id: "chain_integrity",
      label: "Chain integrity",
      passed: false,
      evidence:
        "No task has a started audit chain, so chain integrity could not be verified. Start a chain on a task (initChain) and re-run the probe.",
    });
  } else {
    const targetEntries = entryRows.filter((e) => e.taskId === chainTarget.id);
    const ver = await computeVerification(chainTarget, targetEntries);
    checks.push({
      id: "chain_integrity",
      label: "Chain integrity",
      passed: ver.ok,
      evidence: ver.ok
        ? `Task #${chainTarget.id} "${chainTarget.title}": chain verified — ${ver.entriesChecked} chained entr${ver.entriesChecked === 1 ? "y" : "ies"} checked from genesis entry #${ver.genesisEntryId ?? "?"}, head ${ver.headHash ? `${ver.headHash.slice(0, 12)}…` : "n/a"}.`
        : `Task #${chainTarget.id} "${chainTarget.title}": chain FAILED — reason "${ver.reason ?? "unknown"}", first failing entry ${ver.firstMismatchEntryId !== null ? `#${ver.firstMismatchEntryId}` : "n/a"}, ${ver.entriesChecked} entr${ver.entriesChecked === 1 ? "y" : "ies"} checked before the failure.`,
    });
  }

  // (b) Action round-trip — the three read paths must agree on the
  // task count: the task list, fleet telemetry totals, fleet health.
  const listCount = taskRows.length;
  const totals = computeFleetTotals(taskRows, waveRows, entryRows);
  const healthRows = taskRows.map((task) =>
    computeFleetHealthRow(
      task,
      waveRows.filter((w) => w.taskId === task.id),
      entryRows.filter((e) => e.taskId === task.id),
      now,
    ),
  );
  const roundtripPassed =
    listCount === totals.taskCount && listCount === healthRows.length;
  checks.push({
    id: "action_roundtrip",
    label: "Action round-trip",
    passed: roundtripPassed,
    evidence: roundtripPassed
      ? `Task count agrees across all three reads: listTasks ${listCount}, getTelemetry fleet totals ${totals.taskCount}, getFleetHealth rows ${healthRows.length}.`
      : `Task count MISMATCH: listTasks ${listCount}, getTelemetry fleet totals ${totals.taskCount}, getFleetHealth rows ${healthRows.length} — the read paths disagree.`,
  });

  // (c) Scaffold dry-check — the W2 scaffolding contract: at least one
  // task carries waves and a prompt. Structural only; creates nothing.
  const scaffolded = taskRows.filter(
    (t) =>
      t.prompt.trim().length > 0 && waveRows.some((w) => w.taskId === t.id),
  );
  const scaffoldExample = scaffolded[0] ?? null;
  checks.push({
    id: "scaffold",
    label: "Scaffold dry-check",
    passed: scaffolded.length > 0,
    evidence:
      scaffolded.length > 0 && scaffoldExample
        ? `${scaffolded.length} task${scaffolded.length === 1 ? "" : "s"} carr${scaffolded.length === 1 ? "ies" : "y"} waves and a prompt (e.g. task #${scaffoldExample.id} "${scaffoldExample.title}" with ${waveRows.filter((w) => w.taskId === scaffoldExample.id).length} wave${waveRows.filter((w) => w.taskId === scaffoldExample.id).length === 1 ? "" : "s"}). Structural check only — nothing was created.`
        : "No task carries both waves and a prompt — the recorded W2 scaffolding contract (a task with a prompt and a wave TODO) is missing.",
  });

  // (d) Data integrity — wave counts and referential integrity.
  const taskIds = new Set(taskRows.map((t) => t.id));
  const overDone = taskRows.filter((t) => {
    const taskWaves = waveRows.filter((w) => w.taskId === t.id);
    return taskWaves.filter((w) => w.status === "done").length > taskWaves.length;
  });
  const orphanEntries = entryRows.filter((e) => !taskIds.has(e.taskId));
  const orphanWaves = waveRows.filter((w) => !taskIds.has(w.taskId));
  const integrityPassed =
    overDone.length === 0 && orphanEntries.length === 0 && orphanWaves.length === 0;
  checks.push({
    id: "data_integrity",
    label: "Data integrity",
    passed: integrityPassed,
    evidence: integrityPassed
      ? `Checked ${taskRows.length} task${taskRows.length === 1 ? "" : "s"}, ${waveRows.length} wave${waveRows.length === 1 ? "" : "s"} and ${entryRows.length} entr${entryRows.length === 1 ? "y" : "ies"}: no task has more done waves than total waves, no entry references a missing task, no wave references a missing task.`
      : `Integrity violations: ${overDone.length} task${overDone.length === 1 ? "" : "s"} with more done waves than total waves${overDone.length > 0 ? ` (${overDone.map((t) => `#${t.id}`).join(", ")})` : ""}, ${orphanEntries.length} entr${orphanEntries.length === 1 ? "y" : "ies"} referencing a missing task${orphanEntries.length > 0 ? ` (entries ${orphanEntries.slice(0, 10).map((e) => `#${e.id}`).join(", ")})` : ""}, ${orphanWaves.length} wave${orphanWaves.length === 1 ? "" : "s"} referencing a missing task${orphanWaves.length > 0 ? ` (waves ${orphanWaves.slice(0, 10).map((w) => `#${w.id}`).join(", ")})` : ""}.`,
  });

  return checks;
}

function formatProbeBody(probe: ProbeOut): string {
  const lines = [
    `Regression probe #${probe.id} — ${probe.summary}`,
    `Space health: ${probe.health.toUpperCase()} (derived from this probe: ${probe.passedCount} of ${probe.totalCount} checks passed).`,
    "",
  ];
  for (const c of probe.checks) {
    lines.push(`- [${c.passed ? "PASS" : "FAIL"}] ${c.label}: ${c.evidence}`);
  }
  lines.push(
    "",
    "Recorded via runProbe. The probe is read-only apart from storing its own result — it creates no tasks, waves, or entries beyond this summary.",
  );
  return lines.join("\n");
}

// — Status pages, chat bridges, subscriptions (Wave 16) ———————————————————
// The status page is a stakeholder-safe projection of one programme: title,
// derived status, wave progress, last activity, the current block summary
// (when blocked) and milestones. It deliberately never carries the raw
// prompt, the uplifted prompt, tool-call bodies or results, other entry
// bodies, or tracker internals — and every string it does carry passes
// through redactSecrets first, so a credential-shaped string that slipped
// into a title or a block note cannot leak through this view.

function truncateText(text: string, max: number): string {
  return text.length > max ? `${text.slice(0, max)}…` : text;
}

type SubscriptionRow = typeof schema.subscriptions.$inferSelect;

const subscriptionEventClass = z.enum(["milestones", "blocks"]);
type SubscriptionEventClass = z.infer<typeof subscriptionEventClass>;

const subscriptionOut = z.object({
  id: z.number(),
  taskId: z.number(),
  taskTitle: z.string(),
  subscriber: z.string(),
  events: z.array(subscriptionEventClass),
  createdAt: z.string(),
});
type SubscriptionOut = z.infer<typeof subscriptionOut>;

function normalizeSubscriptionEvents(value: unknown): SubscriptionEventClass[] {
  if (!Array.isArray(value)) return [];
  return value.filter(
    (v): v is SubscriptionEventClass => v === "milestones" || v === "blocks",
  );
}

function toSubscriptionOut(row: SubscriptionRow, taskTitle: string): SubscriptionOut {
  return {
    id: row.id,
    taskId: row.taskId,
    taskTitle,
    subscriber: row.subscriber,
    events: normalizeSubscriptionEvents(row.events),
    createdAt: row.createdAt.toISOString(),
  };
}

const statusPageOut = z.object({
  taskId: z.number(),
  title: z.string(),
  status: taskStatus,
  statusLine: z.string(),
  wavesDone: z.number(),
  waveTotal: z.number(),
  waves: z.array(
    z.object({
      position: z.number(),
      title: z.string(),
      status: waveStatus,
    }),
  ),
  lastActivityAt: z.string(),
  blockSummary: z.string().nullable(),
  milestones: z.array(
    z.object({
      position: z.number(),
      title: z.string(),
      completedAt: z.string(),
    }),
  ),
});
type StatusPageOut = z.infer<typeof statusPageOut>;

const bridgeChannelOut = z.object({
  id: z.string(),
  name: z.string(),
  status: z.enum(["connected", "linked-pending", "not-connected"]),
  note: z.string(),
});
type BridgeChannelOut = z.infer<typeof bridgeChannelOut>;

// The fixed, honest bridge registry. Only channels the Space can actually
// stand behind are listed as connected; anything without a real bridge is
// named as not connected rather than implied.
const BRIDGE_REGISTRY: BridgeChannelOut[] = [
  {
    id: "main-chat",
    name: "Main chat",
    status: "connected",
    note: "Connected — the reconcile/sentinel path posts block notices there.",
  },
  {
    id: "in-space-replies",
    name: "In-Space thread replies",
    status: "connected",
    note: "Connected — since Wave 26 a reply left in a task thread is emitted as an owner.reply_received bus event the moment it lands (see readEvents), and listUserReplies lists replies for the owning lane; the reconcile path routes them to that lane from those two surfaces.",
  },
  {
    id: "whatsapp",
    name: "WhatsApp",
    status: "linked-pending",
    note: "Linked as a channel as of 2026-12-17 — the notification consumer lands at Wave 44, so programme events are not mirrored there yet.",
  },
  {
    id: "slack",
    name: "Slack",
    status: "not-connected",
    note: "Not connected — no bridge exists for this channel.",
  },
  {
    id: "email",
    name: "Email",
    status: "not-connected",
    note: "Not connected — no bridge exists for this channel.",
  },
  {
    id: "discord",
    name: "Discord",
    status: "not-connected",
    note: "Not connected — no bridge exists for this channel.",
  },
  {
    id: "telegram",
    name: "Telegram",
    status: "not-connected",
    note: "Not connected — no bridge exists for this channel.",
  },
];

const feedEventOut = z.object({
  entryId: z.number(),
  type: subscriptionEventClass,
  summary: z.string(),
  at: z.string(),
});
type FeedEventOut = z.infer<typeof feedEventOut>;

// Classifies one status entry for subscription feeds: a wave transition to
// done is a milestone; a wave transition to blocked, or a task status set
// to blocked, is a block. Everything else is neither.
function classifyStatusEntry(body: string): SubscriptionEventClass | null {
  const transition = parseWaveTransition(body);
  if (transition) {
    if (transition.to === "done") return "milestones";
    if (transition.to === "blocked") return "blocks";
    return null;
  }
  const override = parseTaskStatusOverride(body);
  if (override.isOverrideEntry && override.override === "blocked") return "blocks";
  return null;
}

// — Post-mortems + pattern mining (Wave 17) ————————————————————————————————
// generatePostmortem builds a structured draft from ONE task's own record
// only: its waves and their completion times, its blocked status periods,
// the decision log rows for the task plus approval resolutions recorded
// on-thread, and its gate/verification history (verification and probe
// runs recorded on-thread, plus the current audit-chain status where a
// chain exists). The lessons section is EXTRACTIVE only: every lesson is
// a verbatim-shortened excerpt of a recorded block or failure entry —
// nothing is paraphrased into advice and nothing is invented. The draft's
// first line states that plainly (POSTMORTEM_DISCLAIMER).
//
// recordPostmortem is how a completed programme gets its post-mortem onto
// the thread: the coordinator calls it when a programme completes and it
// appends the generated draft as a note entry whose body says it was
// recorded via recordPostmortem. There is no in-Space completion trigger.
//
// minePatterns is computed across all tasks at read time and creates
// nothing: blocked status entries and error tool calls are scanned for
// shared key terms, and a term is only surfaced as a cluster when at
// least two distinct programmes are affected. Every cluster is framed as
// a candidate systemic fix surfaced for the owner, NOT commissioned.

const POSTMORTEM_DISCLAIMER =
  "Draft generated from the programme record — lessons are extracted from recorded block/failure entries, not authored analysis.";

const PATTERN_FRAMING =
  "candidate systemic fix — surfaced for the owner, NOT commissioned";

function formatDurationMinutesPm(totalMinutes: number): string {
  if (totalMinutes < 60) return `${totalMinutes}m`;
  const days = Math.floor(totalMinutes / 1440);
  const hours = Math.floor((totalMinutes % 1440) / 60);
  const minutes = totalMinutes % 60;
  if (days > 0) return `${days}d ${hours}h ${minutes}m`;
  return `${hours}h ${minutes}m`;
}

// A status entry starts a blocked period when it records a wave moving
// to blocked, the task status being set to blocked, or — for free-form
// status notes — when it mentions "blocked" without recording a move
// away from blocked. A transition OUT of blocked (blocked → running) is
// an unblock, never a block start. Generated bodies that merely QUOTE
// the word (approval resolutions quoting the question, Planner
// owner-switch records, rename records quoting a title) are not block
// records (PR #135 review F-38) and never reach the fallback.
function isBlockStartEntry(entry: EntryRow): boolean {
  if (entry.kind !== "status") return false;
  const transition = parseWaveTransition(entry.body);
  if (transition) return transition.to === "blocked";
  const override = parseTaskStatusOverride(entry.body);
  if (override.isOverrideEntry) return override.override === "blocked";
  if (
    entry.body.startsWith("Approval #") ||
    entry.body.startsWith("Planner:") ||
    entry.body.startsWith("Task renamed") ||
    entry.body.startsWith("Lane action dispatched:")
  ) {
    return false;
  }
  return entry.body.toLowerCase().includes("blocked");
}

function isBlockEndEntry(entry: EntryRow): boolean {
  if (entry.kind !== "status") return false;
  const transition = parseWaveTransition(entry.body);
  if (transition) return transition.to !== "blocked";
  const override = parseTaskStatusOverride(entry.body);
  if (override.isOverrideEntry) return override.override !== "blocked";
  return false;
}

const postmortemWaveItem = z.object({
  position: z.number(),
  title: z.string(),
  status: waveStatus,
  completedAt: z.string().nullable(),
});
type PostmortemWaveItem = z.infer<typeof postmortemWaveItem>;

const postmortemBlockItem = z.object({
  entryId: z.number(),
  startedAt: z.string(),
  endedAt: z.string().nullable(),
  durationMinutes: z.number().nullable(),
  durationLabel: z.string().nullable(),
  ongoing: z.boolean(),
  excerpt: z.string(),
});
type PostmortemBlockItem = z.infer<typeof postmortemBlockItem>;

const postmortemDecisionItem = z.object({
  source: z.enum(["decision_log", "approval_resolution"]),
  id: z.number().nullable(),
  ruling: z.string(),
  context: z.string(),
  decidedBy: z.string().nullable(),
  createdAt: z.string(),
  entryId: z.number().nullable(),
});
type PostmortemDecisionItem = z.infer<typeof postmortemDecisionItem>;

const postmortemGateItem = z.object({
  kind: z.enum(["verification", "probe", "chain_genesis", "chain_status"]),
  entryId: z.number().nullable(),
  summary: z.string(),
  at: z.string(),
});
type PostmortemGateItem = z.infer<typeof postmortemGateItem>;

const postmortemLessonItem = z.object({
  entryId: z.number(),
  kind: z.enum(["block", "failure"]),
  excerpt: z.string(),
  at: z.string(),
});
type PostmortemLessonItem = z.infer<typeof postmortemLessonItem>;

const postmortemOut = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
  status: taskStatus,
  statusLine: z.string(),
  generatedAt: z.string(),
  disclaimer: z.string(),
  timeline: z.object({
    createdAt: z.string(),
    lastActivityAt: z.string(),
    totalDurationMinutes: z.number(),
    totalDurationLabel: z.string(),
    wavesDone: z.number(),
    waveTotal: z.number(),
    waves: z.array(postmortemWaveItem),
  }),
  blocks: z.array(postmortemBlockItem),
  decisions: z.array(postmortemDecisionItem),
  gateHistory: z.array(postmortemGateItem),
  lessons: z.array(postmortemLessonItem),
  draftText: z.string(),
});
type PostmortemOut = z.infer<typeof postmortemOut>;

async function buildPostmortem(
  task: TaskRow,
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  decisionRows: DecisionRow[],
  approvalRows: ApprovalRow[],
): Promise<PostmortemOut> {
  const generatedAt = new Date();
  const sortedWaves = [...waveRows].sort((a, b) => a.position - b.position);
  const sortedEntries = [...entryRows].sort((a, b) => a.id - b.id);
  const derived = deriveStatus(task, sortedWaves);
  const lastActivity = computeLastActivity(task, sortedEntries);
  const totalDurationMinutes = Math.max(
    0,
    Math.floor((lastActivity.getTime() - task.createdAt.getTime()) / 60000),
  );

  // Timeline: wave completion times come from the status entry recording
  // each wave's transition to done (the same source the status page
  // uses), falling back to the wave record's own last-change time.
  const waves: PostmortemWaveItem[] = sortedWaves.map((w) => {
    let completedAt: string | null = null;
    if (w.status === "done") {
      let doneAt: Date | null = null;
      for (const e of sortedEntries) {
        if (e.kind !== "status") continue;
        const parsed = parseWaveTransition(e.body);
        if (parsed && waveTransitionMatches(parsed, w) && parsed.to === "done") {
          doneAt = e.createdAt;
        }
      }
      completedAt = (doneAt ?? w.statusChangedAt).toISOString();
    }
    return { position: w.position, title: w.title, status: w.status, completedAt };
  });

  // Blocks: one item per blocked status period. The period ends at the
  // next status entry recording a move away from blocked; when no such
  // entry exists the period is ongoing if the task is still blocked
  // (duration measured to now), otherwise it is closed at last activity.
  const statusEntries = sortedEntries.filter((e) => e.kind === "status");
  const blocks: PostmortemBlockItem[] = [];
  for (let i = 0; i < statusEntries.length; i++) {
    const entry = statusEntries[i];
    if (!entry || !isBlockStartEntry(entry)) continue;
    let endEntry: EntryRow | null = null;
    for (let j = i + 1; j < statusEntries.length; j++) {
      const candidate = statusEntries[j];
      if (candidate && isBlockEndEntry(candidate)) {
        endEntry = candidate;
        break;
      }
    }
    let endedAt: string | null = null;
    let durationMinutes: number | null = null;
    let ongoing = false;
    if (endEntry) {
      endedAt = endEntry.createdAt.toISOString();
      durationMinutes = Math.max(
        0,
        Math.floor((endEntry.createdAt.getTime() - entry.createdAt.getTime()) / 60000),
      );
    } else if (derived.status === "blocked") {
      ongoing = true;
      durationMinutes = Math.max(
        0,
        Math.floor((generatedAt.getTime() - entry.createdAt.getTime()) / 60000),
      );
    } else {
      endedAt = lastActivity.toISOString();
      durationMinutes = Math.max(
        0,
        Math.floor((lastActivity.getTime() - entry.createdAt.getTime()) / 60000),
      );
    }
    blocks.push({
      entryId: entry.id,
      startedAt: entry.createdAt.toISOString(),
      endedAt,
      durationMinutes,
      durationLabel:
        durationMinutes !== null ? formatDurationMinutesPm(durationMinutes) : null,
      ongoing,
      excerpt: excerptOf(entry.body, 300),
    });
  }

  // Decisions: the task's decision-log rows, plus approval resolutions
  // recorded on-thread that are not already in the log (resolving an
  // approval writes both, so dedupe on the resolution entry id).
  const decisions: PostmortemDecisionItem[] = decisionRows
    .filter((r) => r.taskId === task.id)
    .sort((a, b) => a.id - b.id)
    .map((r) => ({
      source: "decision_log" as const,
      id: r.id,
      ruling: r.ruling,
      context: r.context,
      decidedBy: r.decidedBy,
      createdAt: r.createdAt.toISOString(),
      entryId: r.sourceEntryId,
    }));
  const loggedEntryIds = new Set(
    decisions.map((d) => d.entryId).filter((v): v is number => v !== null),
  );
  for (const e of sortedEntries) {
    if (e.kind !== "status") continue;
    if (!e.body.startsWith("Approval #") || !e.body.includes("resolved")) continue;
    if (loggedEntryIds.has(e.id)) continue;
    const match = e.body.match(
      /^Approval #(\d+) resolved — Question: (.*?) · Ruling: (.*)$/s,
    );
    decisions.push({
      source: "approval_resolution",
      id: match && match[1] ? Number(match[1]) : null,
      ruling: match && match[3] ? match[3] : excerptOf(e.body, 300),
      context: match && match[2] ? match[2] : "",
      decidedBy: "Ove",
      createdAt: e.createdAt.toISOString(),
      entryId: e.id,
    });
    loggedEntryIds.add(e.id);
  }
  for (const a of approvalRows) {
    if (a.taskId !== task.id || a.status !== "resolved") continue;
    if (a.resolutionEntryId !== null && loggedEntryIds.has(a.resolutionEntryId)) {
      continue;
    }
    decisions.push({
      source: "approval_resolution",
      id: a.id,
      ruling: a.chosenOption ?? "",
      context: a.question,
      decidedBy: "Ove",
      createdAt: (a.resolvedAt ?? a.createdAt).toISOString(),
      entryId: a.resolutionEntryId,
    });
    if (a.resolutionEntryId !== null) loggedEntryIds.add(a.resolutionEntryId);
  }
  decisions.sort((a, b) => a.createdAt.localeCompare(b.createdAt));

  // Gate / verification history: verification and probe runs recorded
  // on-thread, chain genesis, and the chain's current status where a
  // chain has been started.
  const gateHistory: PostmortemGateItem[] = [];
  for (const e of sortedEntries) {
    if (e.body.includes("Independent verification")) {
      gateHistory.push({
        kind: "verification",
        entryId: e.id,
        summary: excerptOf(e.body, 300),
        at: e.createdAt.toISOString(),
      });
    } else if (e.body.includes("Regression probe")) {
      gateHistory.push({
        kind: "probe",
        entryId: e.id,
        summary: excerptOf(e.body, 300),
        at: e.createdAt.toISOString(),
      });
    } else if (e.kind === "chain_genesis") {
      gateHistory.push({
        kind: "chain_genesis",
        entryId: e.id,
        summary: excerptOf(e.body, 300),
        at: e.createdAt.toISOString(),
      });
    }
  }
  const chain = chainStateOf(task, sortedEntries);
  if (chain.started) {
    const ver = await computeVerification(task, sortedEntries);
    gateHistory.push({
      kind: "chain_status",
      entryId: null,
      summary: ver.ok
        ? `Audit chain verified at generation time — ${ver.entriesChecked} chained entr${ver.entriesChecked === 1 ? "y" : "ies"} checked, head ${ver.headHash ? `${ver.headHash.slice(0, 12)}…` : "n/a"}.`
        : `Audit chain NOT verified at generation time — reason "${ver.reason ?? "unknown"}", first failing entry ${ver.firstMismatchEntryId !== null ? `#${ver.firstMismatchEntryId}` : "n/a"}, ${ver.entriesChecked} entries checked.`,
      at: generatedAt.toISOString(),
    });
  }
  gateHistory.sort((a, b) => a.at.localeCompare(b.at));

  // Lessons — extractive only: the block excerpts above, plus one
  // verbatim-shortened excerpt per failed (error) tool call. Nothing is
  // reworded into advice.
  const lessons: PostmortemLessonItem[] = [];
  for (const b of blocks) {
    lessons.push({
      entryId: b.entryId,
      kind: "block",
      excerpt: b.excerpt,
      at: b.startedAt,
    });
  }
  for (const e of sortedEntries) {
    if (e.kind !== "tool_call" || e.toolStatus !== "error") continue;
    const raw = e.callSummary ? `${e.callSummary} — ${e.body}` : e.body;
    lessons.push({
      entryId: e.id,
      kind: "failure",
      excerpt: excerptOf(raw, 240),
      at: e.createdAt.toISOString(),
    });
  }
  lessons.sort((a, b) => a.entryId - b.entryId);

  const timeline = {
    createdAt: task.createdAt.toISOString(),
    lastActivityAt: lastActivity.toISOString(),
    totalDurationMinutes,
    totalDurationLabel: formatDurationMinutesPm(totalDurationMinutes),
    wavesDone: derived.done,
    waveTotal: derived.total,
    waves,
  };

  const lines: string[] = [
    POSTMORTEM_DISCLAIMER,
    "",
    `Post-mortem — ${task.title} (Task #${task.id})`,
    `Generated ${generatedAt.toISOString()} · Status: ${derived.statusLine}`,
    "",
    "Timeline",
    `- Created: ${timeline.createdAt}`,
    `- Last activity: ${timeline.lastActivityAt}`,
    `- Total duration: ${timeline.totalDurationLabel} (${timeline.totalDurationMinutes} minutes, creation to last activity)`,
    `- Waves: ${timeline.wavesDone} of ${timeline.waveTotal} ticked`,
  ];
  for (const w of waves) {
    lines.push(
      `  - Wave ${w.position} — ${w.title}: ${w.status}${w.completedAt ? ` · completed ${w.completedAt}` : ""}`,
    );
  }
  lines.push("", `Blocks (${blocks.length})`);
  if (blocks.length === 0) {
    lines.push("- No blocked periods recorded.");
  } else {
    for (const b of blocks) {
      lines.push(
        `- [entry #${b.entryId}] from ${b.startedAt}${b.ongoing ? " · still blocked" : b.endedAt ? ` to ${b.endedAt}` : ""}${b.durationLabel ? ` · duration ${b.durationLabel}` : ""} — ${b.excerpt}`,
      );
    }
  }
  lines.push("", `Decisions (${decisions.length})`);
  if (decisions.length === 0) {
    lines.push("- No decisions recorded for this programme.");
  } else {
    for (const d of decisions) {
      lines.push(
        `- [${d.source === "decision_log" ? `decision #${d.id ?? "?"}` : `approval resolution${d.entryId !== null ? ` · entry #${d.entryId}` : ""}`} · ${d.createdAt}${d.decidedBy ? ` · decided by ${d.decidedBy}` : ""}] ${d.ruling}${d.context ? ` — context: ${d.context}` : ""}`,
      );
    }
  }
  lines.push("", `Gate / verification history (${gateHistory.length})`);
  if (gateHistory.length === 0) {
    lines.push("- No verification runs, probe runs, or audit chain recorded.");
  } else {
    for (const g of gateHistory) {
      lines.push(
        `- [${g.kind}${g.entryId !== null ? ` · entry #${g.entryId}` : ""} · ${g.at}] ${g.summary}`,
      );
    }
  }
  lines.push(
    "",
    "Lessons — extracted only",
    "Each line below is a verbatim-shortened excerpt of a recorded block or failure entry. No lesson has been authored or inferred.",
  );
  if (lessons.length === 0) {
    lines.push("- No block or failure excerpts recorded — no lessons can be extracted.");
  } else {
    for (const l of lessons) {
      lines.push(`- [entry #${l.entryId} · ${l.kind} · ${l.at}] ${l.excerpt}`);
    }
  }

  return {
    taskId: task.id,
    taskTitle: task.title,
    status: derived.status,
    statusLine: derived.statusLine,
    generatedAt: generatedAt.toISOString(),
    disclaimer: POSTMORTEM_DISCLAIMER,
    timeline,
    blocks,
    decisions,
    gateHistory,
    lessons,
    draftText: lines.join("\n"),
  };
}

const patternAffectedTask = z.object({
  taskId: z.number(),
  taskTitle: z.string(),
});

const patternExcerpt = z.object({
  entryId: z.number(),
  taskId: z.number(),
  taskTitle: z.string(),
  excerpt: z.string(),
  at: z.string(),
});
type PatternExcerpt = z.infer<typeof patternExcerpt>;

const patternCluster = z.object({
  term: z.string(),
  framing: z.string(),
  affectedCount: z.number(),
  occurrenceCount: z.number(),
  affectedTasks: z.array(patternAffectedTask),
  evidenceEntryIds: z.array(z.number()),
  excerpts: z.array(patternExcerpt),
});
type PatternCluster = z.infer<typeof patternCluster>;

// Shared key terms for pattern mining. The first six are the terms the
// wave names; the rest are the recurring infrastructure causes in this
// fleet's record. Matching runs over the lowercased body + call summary
// + tool name of blocked status entries and error tool calls only.
const PATTERN_TERMS: { term: string; test: (lower: string) => boolean }[] = [
  { term: "realm", test: (t) => /\brealm\b/.test(t) },
  { term: "pre-flight", test: (t) => /pre[-\s]?flight/.test(t) },
  { term: "ci", test: (t) => /\bci\b/.test(t) || t.includes("continuous integration") },
  { term: "review", test: (t) => /\breview\b/.test(t) },
  { term: "disk", test: (t) => /\bdisk\b/.test(t) || t.includes("no space") || t.includes("storage full") },
  { term: "gate", test: (t) => /\bgate\b/.test(t) },
  { term: "sandbox", test: (t) => /\bsandbox/.test(t) },
  { term: "daemon", test: (t) => /\bdaemon\b/.test(t) },
  { term: "merge", test: (t) => /\bmerg/.test(t) },
  { term: "timeout", test: (t) => t.includes("timeout") || t.includes("timed out") },
  { term: "token", test: (t) => /\btoken/.test(t) },
  { term: "build", test: (t) => /\bbuild\b/.test(t) },
  { term: "auth", test: (t) => /\bauth/.test(t) },
  { term: "database", test: (t) => /\bdatabase\b/.test(t) || /\bdb\b/.test(t) },
  { term: "network", test: (t) => /\bnetwork\b/.test(t) },
  { term: "version", test: (t) => /\bversion\b/.test(t) },
  { term: "deploy", test: (t) => /\bdeploy/.test(t) },
  { term: "permission", test: (t) => t.includes("permission") || t.includes("denied") },
];

function computePatternClusters(
  taskRows: TaskRow[],
  entryRows: EntryRow[],
): { clusters: PatternCluster[]; scannedEntries: number } {
  const titles = new Map(taskRows.map((t) => [t.id, t.title]));
  const evidence = entryRows.filter(
    (e) =>
      (e.kind === "tool_call" && e.toolStatus === "error") || isBlockStartEntry(e),
  );
  type Acc = {
    taskIds: Set<number>;
    entryIds: number[];
    excerpts: PatternExcerpt[];
  };
  const byTerm = new Map<string, Acc>();
  for (const e of evidence) {
    const lower = `${e.body} ${e.callSummary ?? ""} ${e.toolName ?? ""}`.toLowerCase();
    for (const { term, test } of PATTERN_TERMS) {
      if (!test(lower)) continue;
      const acc = byTerm.get(term) ?? {
        taskIds: new Set<number>(),
        entryIds: [],
        excerpts: [],
      };
      acc.taskIds.add(e.taskId);
      acc.entryIds.push(e.id);
      if (acc.excerpts.length < 25) {
        acc.excerpts.push({
          entryId: e.id,
          taskId: e.taskId,
          taskTitle: titles.get(e.taskId) ?? `Task #${e.taskId}`,
          excerpt: excerptOf(e.callSummary ? `${e.callSummary} — ${e.body}` : e.body, 240),
          at: e.createdAt.toISOString(),
        });
      }
      byTerm.set(term, acc);
    }
  }
  const clusters: PatternCluster[] = [];
  for (const [term, acc] of byTerm.entries()) {
    if (acc.taskIds.size < 2) continue;
    const affectedTasks = [...acc.taskIds]
      .sort((a, b) => a - b)
      .map((taskId) => ({
        taskId,
        taskTitle: titles.get(taskId) ?? `Task #${taskId}`,
      }));
    clusters.push({
      term,
      framing: PATTERN_FRAMING,
      affectedCount: affectedTasks.length,
      occurrenceCount: acc.entryIds.length,
      affectedTasks,
      evidenceEntryIds: [...acc.entryIds].sort((a, b) => a - b),
      excerpts: acc.excerpts,
    });
  }
  clusters.sort(
    (a, b) =>
      b.affectedCount - a.affectedCount ||
      b.occurrenceCount - a.occurrenceCount ||
      a.term.localeCompare(b.term),
  );
  return { clusters, scannedEntries: evidence.length };
}

// — Custom dashboards + API surface (Wave 18) ————————————————————————————
// A dashboard stores config only: a name, pinned task ids, and a widget
// selection from a fixed set. The Dashboards view computes every widget
// live at read time from the existing fleet actions (getFleetHealth,
// getTelemetry, getAnomalies, getFleetDigest, minePatterns) — nothing
// about the fleet is ever snapshotted into the dashboards table.

const dashboardWidget = z.enum([
  "fleetHealth",
  "telemetry",
  "anomalies",
  "digestSummary",
  "patterns",
]);
type DashboardWidgetInput = z.infer<typeof dashboardWidget>;

const dashboardOut = z.object({
  id: z.number(),
  name: z.string(),
  pinnedTaskIds: z.array(z.number()),
  widgets: z.array(dashboardWidget),
  createdAt: z.string(),
  updatedAt: z.string(),
});
type DashboardOut = z.infer<typeof dashboardOut>;

type DashboardRow = typeof schema.dashboards.$inferSelect;

function normalizeDashboardWidgets(value: unknown): DashboardWidgetInput[] {
  if (!Array.isArray(value)) return [];
  const allowed: DashboardWidgetInput[] = [
    "fleetHealth",
    "telemetry",
    "anomalies",
    "digestSummary",
    "patterns",
  ];
  return [...new Set(value.filter((v): v is DashboardWidgetInput =>
    typeof v === "string" && (allowed as string[]).includes(v),
  ))];
}

function normalizePinnedTaskIds(value: unknown): number[] {
  if (!Array.isArray(value)) return [];
  return [...new Set(value.filter((v): v is number =>
    typeof v === "number" && Number.isInteger(v) && v > 0,
  ))];
}

function toDashboardOut(row: DashboardRow): DashboardOut {
  return {
    id: row.id,
    name: row.name,
    pinnedTaskIds: normalizePinnedTaskIds(row.pinnedTaskIds),
    widgets: normalizeDashboardWidgets(row.widgets),
    createdAt: row.createdAt.toISOString(),
    updatedAt: row.updatedAt.toISOString(),
  };
}

// The external-ingestion contract. This is documentation data, computed
// from the real request schemas of the actions below — the argument lists
// and example payloads mirror those schemas exactly. The authentication
// model is stated honestly: there is NO shared token stored in Space
// data. A token kept out of Space data cannot be verified by the Space
// either, so ingestion goes through authenticated action invocation (the
// caller's own Muse session / Space action invocation path), and any
// future token check must live in the calling gateway, not in Space data.
const apiArgDoc = z.object({
  name: z.string(),
  type: z.string(),
  required: z.boolean(),
  description: z.string(),
});

const apiActionDoc = z.object({
  name: z.string(),
  purpose: z.string(),
  args: z.array(apiArgDoc),
  returns: z.string(),
  exampleJson: z.string(),
});
type ApiActionDoc = z.infer<typeof apiActionDoc>;

const apiSurface = z.object({
  generatedAt: z.string(),
  invocation: z.object({
    envelope: z.string(),
    envelopeExampleJson: z.string(),
    note: z.string(),
  }),
  authModel: z.object({
    summary: z.string(),
    detail: z.string(),
    tokenStoredInSpace: z.boolean(),
    tokenCheckLocation: z.string(),
  }),
  actions: z.array(apiActionDoc),
  notes: z.array(z.string()),
});
type ApiSurface = z.infer<typeof apiSurface>;

function buildApiSurface(): ApiSurface {
  const actions: ApiActionDoc[] = [
    {
      name: "createTask",
      purpose:
        "Start tracking a new prompt end-to-end: creates the task card, opens its thread with the prompt (and the uplifted prompt when given), and lays out the wave TODO.",
      args: [
        { name: "title", type: "string (1–160 chars)", required: true, description: "The programme title shown on the card." },
        { name: "prompt", type: "string (1–8000 chars)", required: true, description: "The user's original prompt, verbatim." },
        { name: "upliftedPrompt", type: "string (up to 12000 chars)", required: false, description: "The uplifted prompt; opens the thread as the uplift entry when given." },
        { name: "slaLimitMinutes", type: "number (positive int, up to 10080) or null", required: false, description: "Per-task staleness SLA in minutes; omit or null for the global default of 120." },
        { name: "waves", type: "array of { title, detail, status } (1–30 items)", required: true, description: "The wave TODO. Each wave: title (1–200 chars, required), detail (up to 1000 chars, default \"\"), status (pending | running | done | blocked, default running)." },
      ],
      returns: "{ id } — the new task's id.",
      exampleJson: JSON.stringify(
        {
          action: "createTask",
          args: {
            title: "Example programme",
            prompt: "The user's original prompt, verbatim.",
            upliftedPrompt: "The uplifted version of the prompt.",
            waves: [
              { title: "Wave 1 — set up", detail: "", status: "running" },
              { title: "Wave 2 — build", detail: "", status: "pending" },
            ],
          },
        },
        null,
        2,
      ),
    },
    {
      name: "commissionTask",
      purpose:
        "Commission a new programme from inside the Space (Wave 35): creates the task and its waves (pending, task held at WAITING), writes the handoff status entry ('Commissioned from the Harness — awaiting main-seat pickup', stating that the Space cannot spawn agents and that the main seat will create the tracked parent, wave children and programme state file), and emits task.commissioned on the bus. The entry + event ARE the handoff; nothing is dispatched.",
      args: [
        { name: "title", type: "string (up to 160 chars)", required: false, description: "The programme title; derived from the prompt's first line when omitted." },
        { name: "prompt", type: "string (1–8000 chars)", required: true, description: "The programme prompt, verbatim." },
        { name: "upliftedPrompt", type: "string (up to 12000 chars)", required: false, description: "The uplifted prompt; opens the thread as the uplift entry when given." },
        { name: "waves", type: "array of { title, detail } (1–30 items)", required: true, description: "The wave list. Each wave: title (1–200 chars, required), detail (up to 1000 chars, default \"\"). Waves start pending." },
      ],
      returns: "{ id, handoffEntryId } — the new task's id and the handoff status entry's id.",
      exampleJson: JSON.stringify(
        {
          action: "commissionTask",
          args: {
            prompt: "Build the thing, in two waves.",
            waves: [{ title: "Wave 1 — set up" }, { title: "Wave 2 — build" }],
          },
        },
        null,
        2,
      ),
    },
    {
      name: "recordCommissionPickup",
      purpose:
        "Record the main seat's pickup of a Space-commissioned task (Wave 35): appends the pickup status entry, clears the WAITING hold, and emits task.picked_up. Fails when the task has no outstanding commission handoff or was already picked up.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The commissioned task's id." },
        { name: "pickedUpBy", type: "string (1–200 chars)", required: true, description: "Who picked the commission up (e.g. 'main seat')." },
        { name: "note", type: "string (up to 1000 chars)", required: false, description: "An optional note appended to the pickup entry." },
      ],
      returns: "{ id } — the pickup status entry's id.",
      exampleJson: JSON.stringify(
        {
          action: "recordCommissionPickup",
          args: { taskId: 14, pickedUpBy: "main seat", note: "Tracked parent + wave children created." },
        },
        null,
        2,
      ),
    },
    {
      name: "recordEditEvent",
      purpose:
        "Record a code edit into a task's thread (Wave 35): appends a kind 'edit' entry — callSummary carries the file path, body carries the summary plus the unified diff when given — chained into the task's audit hash chain, and emits edit.recorded. Recorded by the working session as edits happen; the Space itself has no file-system access.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task the edit belongs to." },
        { name: "filePath", type: "string (1–500 chars)", required: true, description: "The edited file's path, shown prominently on the entry." },
        { name: "summary", type: "string (1–1000 chars)", required: true, description: "What the edit changed, in one line." },
        { name: "diffText", type: "string (up to 20000 chars)", required: false, description: "The unified diff; may be empty. Rendered with diff colouring in the thread." },
        { name: "recordedBy", type: "string (1–200 chars)", required: true, description: "The session recording the edit (e.g. 'main seat', a lane label)." },
      ],
      returns: "{ id } — the new edit entry's id.",
      exampleJson: JSON.stringify(
        {
          action: "recordEditEvent",
          args: {
            taskId: 14,
            filePath: "server/src/actions.ts",
            summary: "Add the recordEditEvent action",
            diffText: "@@ -1,1 +1,2 @@\n const a = 1;\n+const b = 2;",
            recordedBy: "main seat",
          },
        },
        null,
        2,
      ),
    },
    {
      name: "logUpdate",
      purpose:
        "Add an agent message to a task's thread: a progress report, a receipt, a verdict, or a blocker write-up in the agent's own voice.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task to log the update on." },
        { name: "body", type: "string (1–12000 chars)", required: true, description: "The update text." },
      ],
      returns: "{ id } — the new thread entry's id.",
      exampleJson: JSON.stringify(
        {
          action: "logUpdate",
          args: { taskId: 14, body: "Wave 2 landed: PR merged at gate 5/5, CI green." },
        },
        null,
        2,
      ),
    },
    {
      name: "logToolCall",
      purpose:
        "Log a tool call into a task's thread with a two-phase lifecycle: call with toolStatus 'running' to create the running entry and get its id back; call again with that id as callId plus the result body and final toolStatus (ok/error) to complete the SAME entry with duration. A one-shot call without callId and with ok/error logs a completed call directly.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task the call belongs to." },
        { name: "toolName", type: "string (1–120 chars)", required: false, description: "The tool that was called. Required when creating an entry (no callId)." },
        { name: "body", type: "string (1–12000 chars)", required: false, description: "The call result (on completion) or a description of the call. On creation, body or summary is required." },
        { name: "summary", type: "string (up to 2000 chars)", required: false, description: "What the tool was called with; kept separate from the result body once the call lands." },
        { name: "toolStatus", type: "\"ok\" | \"error\" | \"running\"", required: false, description: "Defaults to \"ok\". Use \"running\" to open a call, \"ok\"/\"error\" to complete it." },
        { name: "callId", type: "number (positive int)", required: false, description: "The entry id returned when the call was opened; completes that entry in place." },
        { name: "durationMs", type: "number (non-negative int, up to 86400000)", required: false, description: "Call duration; computed from the start time when omitted on completion." },
        { name: "seat", type: "string (1–120 chars)", required: false, description: "Attribution: the seat that made the call (e.g. 'coordinator', 'main', a lane label). Stored exactly as given; omit to leave the call unattributed." },
        { name: "sessionId", type: "string (1–120 chars)", required: false, description: "Attribution: a free-text session label for the call. Stored exactly as given." },
        { name: "model", type: "string (1–120 chars)", required: false, description: "Attribution: a free-text model label for the call. Stored exactly as given." },
      ],
      returns: "{ id } — the thread entry's id (the same id on completion).",
      exampleJson: JSON.stringify(
        {
          action: "logToolCall",
          args: {
            taskId: 14,
            toolName: "muse.exec",
            summary: "Run the test suite",
            toolStatus: "running",
          },
        },
        null,
        2,
      ),
    },
    {
      name: "startToolCall",
      purpose:
        "Start a realtime tool call under a task: creates its thread entry in the running state with a started-at timestamp and the call summary. Complete it later with completeToolCall (or logToolCall with callId).",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task the call belongs to." },
        { name: "toolName", type: "string (1–120 chars)", required: true, description: "The tool being called." },
        { name: "summary", type: "string (1–2000 chars)", required: true, description: "What the tool was called with." },
        { name: "body", type: "string (up to 12000 chars)", required: false, description: "Optional initial body; defaults to the summary." },
        { name: "seat", type: "string (1–120 chars)", required: false, description: "Attribution: the seat making the call (e.g. 'coordinator', 'main', a lane label). Stored exactly as given; omit to leave the call unattributed." },
        { name: "sessionId", type: "string (1–120 chars)", required: false, description: "Attribution: a free-text session label for the call. Stored exactly as given." },
        { name: "model", type: "string (1–120 chars)", required: false, description: "Attribution: a free-text model label for the call. Stored exactly as given." },
      ],
      returns: "{ id } — the running entry's id, to pass as callId to completeToolCall.",
      exampleJson: JSON.stringify(
        {
          action: "startToolCall",
          args: { taskId: 14, toolName: "muse.exec", summary: "Run the test suite" },
        },
        null,
        2,
      ),
    },
    {
      name: "completeToolCall",
      purpose:
        "Complete a running tool call in place: sets its result body, final status (ok or error), completed-at timestamp and duration on the same thread entry that startToolCall / logToolCall created.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task the call belongs to." },
        { name: "callId", type: "number (positive int)", required: true, description: "The entry id returned by startToolCall / logToolCall." },
        { name: "body", type: "string (1–12000 chars)", required: true, description: "The call's result." },
        { name: "toolStatus", type: "\"ok\" | \"error\"", required: false, description: "Final status; defaults to \"ok\"." },
        { name: "durationMs", type: "number (non-negative int, up to 86400000)", required: false, description: "Call duration; computed from the start time when omitted." },
      ],
      returns: "{ id } — the completed entry's id (the same callId).",
      exampleJson: JSON.stringify(
        {
          action: "completeToolCall",
          args: { taskId: 14, callId: 512, body: "Tests passed: 121/121.", toolStatus: "ok" },
        },
        null,
        2,
      ),
    },
    {
      name: "setTaskStatus",
      purpose:
        "Set a task's manual status (waiting, running, blocked, or done), or clear it with null to go back to the wave-derived status. The change is recorded as a status entry in the thread, and the status line keeps showing the wave tick counts.",
      args: [
        { name: "taskId", type: "number (positive int)", required: true, description: "The task to set the status on." },
        { name: "status", type: "\"waiting\" | \"running\" | \"blocked\" | \"done\" | null", required: true, description: "The manual status, or null to return to the wave-derived status." },
        { name: "note", type: "string (up to 1000 chars)", required: false, description: "Optional text for the status entry; defaults to a generated line naming the new status." },
      ],
      returns: "{ ok: true }.",
      exampleJson: JSON.stringify(
        {
          action: "setTaskStatus",
          args: { taskId: 14, status: "blocked", note: "Blocked on the Realm pre-flight — see the latest update." },
        },
        null,
        2,
      ),
    },
    {
      name: "setWaveStatus",
      purpose:
        "Move one wave to pending, running, done, or blocked, and record the change as a status entry in the thread. Done ticks the wave; the task completes only when every wave is ticked.",
      args: [
        { name: "waveId", type: "number (positive int)", required: true, description: "The wave's id (from createTask's layout or getTask's wave list)." },
        { name: "status", type: "\"pending\" | \"running\" | \"done\" | \"blocked\"", required: true, description: "The wave's new status." },
      ],
      returns: "{ ok: true }.",
      exampleJson: JSON.stringify(
        { action: "setWaveStatus", args: { waveId: 87, status: "done" } },
        null,
        2,
      ),
    },
  ];
  return {
    generatedAt: new Date().toISOString(),
    invocation: {
      envelope:
        "Every call is a Space action invocation: an envelope naming the action and carrying its arguments object — { \"action\": \"<actionName>\", \"args\": { … } }. There is no separate HTTP webhook endpoint and no webhook secret: the invocation itself is the authenticated channel (see the authentication model).",
      envelopeExampleJson: JSON.stringify(
        { action: "logUpdate", args: { taskId: 14, body: "…" } },
        null,
        2,
      ),
      note: "Argument names, types and limits below mirror each action's live request schema in this Space; an invocation that fails schema validation is rejected with the field errors and writes nothing.",
    },
    authModel: {
      summary:
        "Calls are authenticated by the caller's own Muse session through the Space action invocation path, and these actions accept only the Space owner or the owner's Muse acting by delegation. No shared local token is stored in Space data.",
      detail:
        "Ingestion goes through authenticated action invocation: the caller invokes these actions as itself, under its own Muse session, and the Space trusts that invocation path — the same path the agent uses to log its own work. A shared local token is NOT stored in Space data, by design: a token kept out of the Space data cannot be verified by the Space either, so the Space performs no token check and claims none. If token-based gating is ever wanted, the check must live in the calling gateway (the component that receives the external call and invokes the action), never in Space data.",
      tokenStoredInSpace: false,
      tokenCheckLocation: "calling gateway (not Space data)",
    },
    actions,
    notes: [
      "createTask is the entry point: every other ingestion action needs the task id it returns (or an existing task's id from listTasks / getTask).",
      "Tool calls are two-phase by design: open with startToolCall (or logToolCall with toolStatus \"running\"), complete with completeToolCall (or logToolCall with callId). A running call left uncompleted reads as still running in the live feed.",
      "Statuses are honest by construction: setTaskStatus sets a manual override, but the status line always carries the wave tick counts, and a task only reads as complete from its waves when every wave is ticked via setWaveStatus.",
      "Writes are append-mostly: logUpdate and the status actions append thread entries; completing a tool call updates its own entry in place. Nothing in this surface deletes a task or rewrites history.",
    ],
  };
}

// — Programme packs, templates, self-audit, voice briefing (Wave 20) ———————
// getProgrammePack assembles a self-contained dossier for one programme:
// the sanitised status page payload (the same buildStatusPage the status
// page action returns, so the sanitisation can never drift), the waves
// with their times, the post-mortem draft, the task's decision-log
// entries and evidence list, and the audit-chain status. The stakeholder-
// visible summary fields are exactly the status page's sanitised fields;
// the decision and evidence sections are the full record and are labelled
// "full record — Space members" in the payload and in the Pack view.
//
// Templates are data only: a named wave list for a programme shape. They
// feed the Wave 2 scaffold-programme.py wave list when the coordinator
// scaffolds a new programme — the Space cannot run that script itself.
// The three built-in templates are seeded ONCE, the first time the
// templates table is read while empty, and carry seeded: true so they
// are distinguishable from user-saved templates.
//
// runSelfAudit scans Space data quality at read time and creates nothing
// except the optional summary entry on the invoking task.
//
// getVoiceBriefingScript renders the fleet digest as a spoken-style
// plain-text script. The Space cannot synthesise audio: rendering is
// performed by the coordinator via the spoken-audio path and the audio
// is attached to the thread there. The script is all this Space returns.

async function buildStatusPage(ctx: Ctx, taskId: number): Promise<StatusPageOut> {
  const db = ctx.db<typeof schema>();
  const [task] = await db
    .select()
    .from(schema.tasks)
    .where(eq(schema.tasks.id, taskId));
  if (!task) throw new Error("That task no longer exists.");
  const waveRows = (
    await db.select().from(schema.waves).where(eq(schema.waves.taskId, taskId))
  ).sort((a, b) => a.position - b.position);
  const entryRows = await db
    .select()
    .from(schema.threadEntries)
    .where(eq(schema.threadEntries.taskId, taskId))
    .orderBy(asc(schema.threadEntries.id));
  const derived = deriveStatus(task, waveRows);
  const lastActivity = computeLastActivity(task, entryRows);

  let blockSummary: string | null = null;
  if (derived.status === "blocked") {
    const blockEntries = entryRows.filter(
      (e) => e.kind === "status" && classifyStatusEntry(e.body) === "blocks",
    );
    const latestBlock = blockEntries[blockEntries.length - 1];
    // Redact before truncating: a cut credential no longer matches.
    blockSummary = truncateText(
      redactSecrets(latestBlock ? latestBlock.body : derived.statusLine),
      240,
    );
  }

  const milestones = waveRows
    .filter((w) => w.status === "done")
    .map((w) => {
      let completedAt: Date | null = null;
      for (const e of entryRows) {
        if (e.kind !== "status") continue;
        const parsed = parseWaveTransition(e.body);
        if (parsed && waveTransitionMatches(parsed, w) && parsed.to === "done") {
          completedAt = e.createdAt;
        }
      }
      return {
        position: w.position,
        title: redactSecrets(w.title),
        completedAt: (completedAt ?? w.statusChangedAt).toISOString(),
      };
    });

  return {
    taskId: task.id,
    title: redactSecrets(task.title),
    status: derived.status,
    statusLine: redactSecrets(derived.statusLine),
    wavesDone: derived.done,
    waveTotal: derived.total,
    waves: waveRows.map((w) => ({
      position: w.position,
      title: redactSecrets(w.title),
      status: w.status,
    })),
    lastActivityAt: lastActivity.toISOString(),
    blockSummary,
    milestones,
  };
}

const packWave = z.object({
  position: z.number(),
  title: z.string(),
  status: waveStatus,
  createdAt: z.string(),
  updatedAt: z.string(),
  completedAt: z.string().nullable(),
});
type PackWave = z.infer<typeof packWave>;

const packChainStatus = z.object({
  started: z.boolean(),
  headHash: z.string().nullable(),
  headEntryId: z.number().nullable(),
  genesisEntryId: z.number().nullable(),
  chainedCount: z.number(),
  verified: z.boolean().nullable(),
  verifiedLine: z.string(),
});
type PackChainStatus = z.infer<typeof packChainStatus>;

const programmePack = z.object({
  taskId: z.number(),
  generatedAt: z.string(),
  statusPage: statusPageOut,
  waves: z.array(packWave),
  postmortem: postmortemOut,
  decisions: z.array(decisionOut),
  evidence: z.array(evidenceOut),
  chain: packChainStatus,
  fullRecordLabel: z.string(),
});
type ProgrammePack = z.infer<typeof programmePack>;

// — Templates ——————————————————————————————————————————————————————————————

const templateShape = z.enum(["takeover", "fix-forward", "migration", "custom"]);
type TemplateShapeOut = z.infer<typeof templateShape>;

const templateOut = z.object({
  id: z.number(),
  name: z.string(),
  shape: templateShape,
  waveTitles: z.array(z.string()),
  notes: z.string(),
  seeded: z.boolean(),
  createdAt: z.string(),
});
type TemplateOut = z.infer<typeof templateOut>;

type TemplateRow = typeof schema.templates.$inferSelect;

function normalizeTemplateWaveTitles(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((v): v is string => typeof v === "string");
}

function toTemplateOut(row: TemplateRow): TemplateOut {
  return {
    id: row.id,
    name: row.name,
    shape: row.shape,
    waveTitles: normalizeTemplateWaveTitles(row.waveTitles),
    notes: row.notes,
    seeded: row.seeded,
    createdAt: row.createdAt.toISOString(),
  };
}

const SEEDED_TEMPLATES: {
  name: string;
  shape: TemplateShapeOut;
  waveTitles: string[];
  notes: string;
}[] = [
  {
    name: "Takeover",
    shape: "takeover",
    waveTitles: ["Pre-flight", "Forensic", "Fix", "Gate", "Write-back"],
    notes:
      "For taking over an existing programme or codebase: prove the binding first, read the record forensically, fix, pass the gate, then write the outcome back.",
  },
  {
    name: "Fix-forward",
    shape: "fix-forward",
    waveTitles: [
      "Register findings",
      "Fix at root",
      "Regression tests",
      "Gate",
      "Close-out",
    ],
    notes:
      "For a known set of findings: register them all first, fix at the root rather than the symptom, prove no regression, pass the gate, close out.",
  },
  {
    name: "Migration",
    shape: "migration",
    waveTitles: [
      "Baselines",
      "Binding",
      "Phased cutover",
      "Verification",
      "Write-back",
    ],
    notes:
      "For moving a system or workflow: capture baselines before touching anything, bind the new path, cut over in phases, verify against the baselines, write back.",
  },
];

// Seeds the three built-in templates ONLY when the templates table is
// completely empty — a table the user has emptied stays empty, and a
// table with any row (seeded or user) is never re-seeded.
async function ensureSeededTemplates(ctx: Ctx): Promise<void> {
  const db = ctx.db<typeof schema>();
  // Seed exactly once, ever (PR #135 review F-27): the library_state
  // marker records that seeding happened, independently of how many
  // templates exist now — deleting every template is a legitimate
  // empty library, not a cue to resurrect the built-ins.
  const [state] = await db
    .select()
    .from(schema.libraryState)
    .where(eq(schema.libraryState.id, 1));
  if (state?.templatesSeeded) return;
  const existing = await db
    .select({ id: schema.templates.id })
    .from(schema.templates)
    .limit(1);
  if (existing.length === 0) {
    // Conflict-tolerant (PR #135 review F-41): the unique name index
    // turns a concurrent seeder's duplicate insert into a no-op.
    await db
      .insert(schema.templates)
      .values(
        SEEDED_TEMPLATES.map((t) => ({
          name: t.name,
          shape: t.shape,
          waveTitles: t.waveTitles,
          notes: t.notes,
          seeded: true,
        })),
      )
      .onConflictDoNothing();
  }
  await db
    .insert(schema.libraryState)
    .values({ id: 1, templatesSeeded: true })
    .onConflictDoUpdate({
      target: schema.libraryState.id,
      set: { templatesSeeded: true },
    });
}

// — Self-audit —————————————————————————————————————————————————————————————

const selfAuditFindingId = z.enum([
  "orphaned_waves",
  "orphaned_entries",
  "prompt_only_tasks",
  "stale_running_tasks",
  "unsupported_done_waves",
  "status_line_disagreements",
  "duplicate_task_titles",
]);

const selfAuditFinding = z.object({
  id: selfAuditFindingId,
  label: z.string(),
  count: z.number(),
  taskIds: z.array(z.number()),
  waveIds: z.array(z.number()),
  entryIds: z.array(z.number()),
  detail: z.string(),
});
type SelfAuditFinding = z.infer<typeof selfAuditFinding>;

const selfAuditReport = z.object({
  generatedAt: z.string(),
  totalFindings: z.number(),
  tasksScanned: z.number(),
  wavesScanned: z.number(),
  entriesScanned: z.number(),
  findings: z.array(selfAuditFinding),
  recordedEntryId: z.number().nullable(),
});
type SelfAuditReport = z.infer<typeof selfAuditReport>;

const STALE_THREAD_DAYS = 7;

function computeSelfAudit(
  taskRows: TaskRow[],
  waveRows: WaveRow[],
  entryRows: EntryRow[],
  evidenceRows: EvidenceRow[],
  now: Date,
): Omit<SelfAuditReport, "recordedEntryId"> {
  const findings: SelfAuditFinding[] = [];
  const taskIds = new Set(taskRows.map((t) => t.id));
  const push = (
    id: z.infer<typeof selfAuditFindingId>,
    label: string,
    affected: { taskIds?: number[]; waveIds?: number[]; entryIds?: number[] },
    detail: string,
  ) => {
    const taskList = [...new Set(affected.taskIds ?? [])].sort((a, b) => a - b);
    const waveList = [...new Set(affected.waveIds ?? [])].sort((a, b) => a - b);
    const entryList = [...new Set(affected.entryIds ?? [])].sort((a, b) => a - b);
    const count = Math.max(taskList.length, waveList.length, entryList.length);
    if (count === 0) return;
    findings.push({
      id,
      label,
      count,
      taskIds: taskList.slice(0, 100),
      waveIds: waveList.slice(0, 100),
      entryIds: entryList.slice(0, 100),
      detail,
    });
  };

  // Orphaned rows: waves / entries pointing at a task that does not exist.
  const orphanWaves = waveRows.filter((w) => !taskIds.has(w.taskId));
  push(
    "orphaned_waves",
    "Orphaned waves (their task no longer exists)",
    { waveIds: orphanWaves.map((w) => w.id), taskIds: orphanWaves.map((w) => w.taskId) },
    `${orphanWaves.length} wave${orphanWaves.length === 1 ? "" : "s"} reference a missing task.`,
  );
  const orphanEntries = entryRows.filter((e) => !taskIds.has(e.taskId));
  push(
    "orphaned_entries",
    "Orphaned thread entries (their task no longer exists)",
    { entryIds: orphanEntries.map((e) => e.id), taskIds: orphanEntries.map((e) => e.taskId) },
    `${orphanEntries.length} thread entr${orphanEntries.length === 1 ? "y" : "ies"} reference a missing task.`,
  );

  // Tasks with nothing on the thread beyond the prompt itself.
  const promptOnly: number[] = [];
  for (const task of taskRows) {
    const taskEntries = entryRows.filter((e) => e.taskId === task.id);
    if (taskEntries.every((e) => e.kind === "prompt")) promptOnly.push(task.id);
  }
  push(
    "prompt_only_tasks",
    "Tasks with no entries beyond the prompt",
    { taskIds: promptOnly },
    `${promptOnly.length} task${promptOnly.length === 1 ? " has" : "s have"} only the opening prompt on the thread — no uplift, updates, or tool calls recorded.`,
  );

  // Running tasks whose thread has been quiet for over 7 days.
  const staleCutoff = now.getTime() - STALE_THREAD_DAYS * 24 * 3600 * 1000;
  const stale: number[] = [];
  for (const task of taskRows) {
    const taskWaves = waveRows.filter((w) => w.taskId === task.id);
    if (deriveStatus(task, taskWaves).status !== "running") continue;
    const last = computeLastActivity(
      task,
      entryRows.filter((e) => e.taskId === task.id),
    );
    if (last.getTime() < staleCutoff) stale.push(task.id);
  }
  push(
    "stale_running_tasks",
    `Running tasks with no activity in ${STALE_THREAD_DAYS} days (stale threads)`,
    { taskIds: stale },
    `${stale.length} running task${stale.length === 1 ? " has" : "s have"} had no thread activity for over ${STALE_THREAD_DAYS} days.`,
  );

  // Waves marked done with no supporting record, per the verifier's
  // support rule (verifyClaim: an ok tool call at or before the done
  // entry, evidence on the task, or an update citing a reference).
  const unsupportedWaves: { waveIds: number[]; taskIds: number[] } = {
    waveIds: [],
    taskIds: [],
  };
  const claims = collectDoneClaims(taskRows, waveRows, entryRows).filter(
    (c) => c.claimType === "wave",
  );
  for (const claim of claims) {
    const taskEntries = entryRows.filter((e) => e.taskId === claim.task.id);
    const taskEvidence = evidenceRows.filter((ev) => ev.taskId === claim.task.id);
    const verdict = verifyClaim(claim, taskEntries, taskEvidence);
    if (verdict.verdict === "unsupported" && claim.wave) {
      unsupportedWaves.waveIds.push(claim.wave.id);
      unsupportedWaves.taskIds.push(claim.task.id);
    }
  }
  push(
    "unsupported_done_waves",
    "Waves marked done with no supporting entry (verifier support rule)",
    unsupportedWaves,
    `${unsupportedWaves.waveIds.length} done wave${unsupportedWaves.waveIds.length === 1 ? " has" : "s have"} no supporting record: no ok tool call at or before the done entry, no evidence on the task, and no update citing a receipt, merge, or PR reference.`,
  );

  // Status disagreements: a manual override of DONE while waves remain
  // unticked — the status line claims completion the wave counts deny.
  const disagreements: number[] = [];
  for (const task of taskRows) {
    if (task.statusOverride !== "done") continue;
    const taskWaves = waveRows.filter((w) => w.taskId === task.id);
    const done = taskWaves.filter((w) => w.status === "done").length;
    if (taskWaves.length === 0 || done < taskWaves.length) disagreements.push(task.id);
  }
  push(
    "status_line_disagreements",
    "Tasks whose status disagrees with their wave counts",
    { taskIds: disagreements },
    `${disagreements.length} task${disagreements.length === 1 ? " is" : "s are"} manually set to done while waves remain unticked — the override leads the status line, but the wave counts do not support completion.`,
  );

  // Duplicate task titles (compared trimmed and case-insensitively).
  const byTitle = new Map<string, number[]>();
  for (const task of taskRows) {
    const key = task.title.trim().toLowerCase();
    const list = byTitle.get(key) ?? [];
    list.push(task.id);
    byTitle.set(key, list);
  }
  const duplicateIds: number[] = [];
  let duplicateGroups = 0;
  for (const ids of byTitle.values()) {
    if (ids.length > 1) {
      duplicateGroups += 1;
      duplicateIds.push(...ids);
    }
  }
  push(
    "duplicate_task_titles",
    "Duplicate task titles",
    { taskIds: duplicateIds },
    `${duplicateIds.length} tasks share a title with at least one other task across ${duplicateGroups} duplicated title${duplicateGroups === 1 ? "" : "s"}.`,
  );

  return {
    generatedAt: now.toISOString(),
    totalFindings: findings.reduce((sum, f) => sum + f.count, 0),
    tasksScanned: taskRows.length,
    wavesScanned: waveRows.length,
    entriesScanned: entryRows.length,
    findings,
  };
}

function formatSelfAuditBody(report: Omit<SelfAuditReport, "recordedEntryId">): string {
  const lines = [
    `Self-audit — scanned ${report.tasksScanned} tasks, ${report.wavesScanned} waves, ${report.entriesScanned} entries: ${report.totalFindings} finding${report.totalFindings === 1 ? "" : "s"} across ${report.findings.length} check${report.findings.length === 1 ? "" : "s"}.`,
    "Recorded via runSelfAudit. The audit flags data-quality issues only — it changes nothing.",
  ];
  if (report.findings.length === 0) {
    lines.push("", "No findings: every check passed.");
  }
  for (const f of report.findings) {
    lines.push("", `${f.label} (${f.count}):`);
    lines.push(`- ${f.detail}`);
    if (f.taskIds.length > 0) lines.push(`- Tasks: ${f.taskIds.map((id) => `#${id}`).join(", ")}`);
    if (f.waveIds.length > 0) lines.push(`- Waves: ${f.waveIds.map((id) => `#${id}`).join(", ")}`);
    if (f.entryIds.length > 0) lines.push(`- Entries: ${f.entryIds.map((id) => `#${id}`).join(", ")}`);
  }
  return lines.join("\n");
}

// — Voice briefing script ——————————————————————————————————————————————————
// Spoken-style plain text: short sentences, no markup, small numbers
// spelled out as words. Built from the same computeFleetDigest the
// Digest view uses, so the script can never disagree with the digest.

const NUMBER_WORDS = [
  "zero", "one", "two", "three", "four", "five", "six", "seven", "eight",
  "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen",
  "sixteen", "seventeen", "eighteen", "nineteen",
];
const TENS_WORDS = [
  "", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy",
  "eighty", "ninety",
];

function spellNumber(n: number): string {
  if (!Number.isFinite(n) || n < 0) return String(n);
  if (n < 20) return NUMBER_WORDS[n] ?? String(n);
  if (n < 100) {
    const tens = Math.floor(n / 10);
    const rest = n % 10;
    return rest === 0
      ? (TENS_WORDS[tens] ?? String(n))
      : `${TENS_WORDS[tens] ?? tens * 10} ${NUMBER_WORDS[rest] ?? rest}`;
  }
  return String(n);
}

function spellAge(minutes: number): string {
  if (minutes < 60) {
    return `${spellNumber(minutes)} minute${minutes === 1 ? "" : "s"}`;
  }
  const days = Math.floor(minutes / 1440);
  const hours = Math.floor((minutes % 1440) / 60);
  const mins = minutes % 60;
  const parts: string[] = [];
  if (days > 0) parts.push(`${spellNumber(days)} day${days === 1 ? "" : "s"}`);
  if (hours > 0) parts.push(`${spellNumber(hours)} hour${hours === 1 ? "" : "s"}`);
  if (days === 0 && mins > 0) {
    parts.push(`${spellNumber(mins)} minute${mins === 1 ? "" : "s"}`);
  }
  return parts.join(" and ") || "under a minute";
}

// Strips anything that reads as markup and guarantees a full stop, so a
// sentence can be dropped into the script as-is.
function spokenText(text: string, max = 220): string {
  const clean = text
    .replace(/[#*_`>[\](){}]/g, " ")
    .replace(/https?:\/\/\S+/g, "a link")
    .replace(/\s+/g, " ")
    .trim();
  const clipped = clean.length > max ? `${clean.slice(0, max).trim()}…` : clean;
  return /[.!?]$/.test(clipped) ? clipped : `${clipped}.`;
}

function capitalizeSentence(text: string): string {
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function buildVoiceBriefingScript(digest: FleetDigest): string {
  const c = digest.counts;
  const lines: string[] = [
    "Fleet briefing.",
    `There are ${spellNumber(c.total)} programmes in total. ${capitalizeSentence(spellNumber(c.running))} running. ${capitalizeSentence(spellNumber(c.blocked))} blocked. ${capitalizeSentence(spellNumber(c.waiting))} waiting. ${capitalizeSentence(spellNumber(c.done))} done.`,
    "",
  ];
  if (digest.landed.length === 0) {
    lines.push("Nothing landed in this window.");
  } else {
    lines.push(
      digest.landed.length === 1
        ? "One wave landed."
        : `${capitalizeSentence(spellNumber(digest.landed.length))} waves landed.`,
    );
    for (const w of digest.landed.slice(0, 12)) {
      lines.push(
        `Wave ${spellNumber(w.position)} of ${spokenText(w.taskTitle, 120).replace(/\.$/, "")}: ${spokenText(w.waveTitle, 120)}`,
      );
    }
    if (digest.landed.length > 12) {
      lines.push(`And ${spellNumber(digest.landed.length - 12)} more landed waves.`);
    }
  }
  lines.push("");
  if (digest.blocked.length === 0) {
    lines.push("Nothing is blocked.");
  } else {
    lines.push(
      digest.blocked.length === 1
        ? "One programme is blocked."
        : `${capitalizeSentence(spellNumber(digest.blocked.length))} programmes are blocked.`,
    );
    for (const b of digest.blocked.slice(0, 12)) {
      const age =
        b.blockAgeMinutes !== null
          ? ` Blocked for ${spellAge(b.blockAgeMinutes)}.`
          : "";
      lines.push(`${spokenText(b.taskTitle, 120)}${age}`);
    }
    if (digest.blocked.length > 12) {
      lines.push(`And ${spellNumber(digest.blocked.length - 12)} more blocked programmes.`);
    }
  }
  lines.push("");
  if (digest.needsYou.total === 0) {
    lines.push("Nothing needs you right now.");
  } else {
    lines.push(
      digest.needsYou.total === 1
        ? "One item needs you."
        : `${capitalizeSentence(spellNumber(digest.needsYou.total))} items need you.`,
    );
    for (const item of digest.needsYou.items.slice(0, 12)) {
      lines.push(
        `${spokenText(item.taskTitle, 120).replace(/\.$/, "")}: ${spokenText(item.question, 200)}`,
      );
    }
    if (digest.needsYou.total > 12) {
      lines.push(`And ${spellNumber(digest.needsYou.total - 12)} more items need you.`);
    }
  }
  if (digest.completed.length > 0) {
    lines.push("");
    lines.push(
      digest.completed.length === 1
        ? "One programme completed in this window."
        : `${capitalizeSentence(spellNumber(digest.completed.length))} programmes completed in this window.`,
    );
    for (const item of digest.completed.slice(0, 12)) {
      lines.push(spokenText(item.taskTitle, 120));
    }
  }
  lines.push("", "End of briefing.");
  return lines.join("\n");
}

// — Commissions + edit events (Wave 35) ————————————————————————————————————
// The shared task-creation core used by createTask and commissionTask:
// insert the task row, then in one batch open its thread with the prompt
// entry (and the uplift entry when given) and lay out the wave TODO.
// Emission and invalidation stay with the callers — createTask emits
// task.created; commissionTask additionally writes the handoff entry and
// emits task.commissioned.
async function insertTaskWithThread(
  ctx: Ctx,
  args: {
    title: string;
    prompt: string;
    upliftedPrompt?: string;
    slaLimitMinutes?: number | null;
    statusOverride?: "waiting" | "running" | "blocked" | "done" | null;
    waves: { title: string; detail: string; status: WaveStatus }[];
  },
): Promise<TaskRow> {
  const db = ctx.db<typeof schema>();
  const [task] = await db
    .insert(schema.tasks)
    .values({
      title: args.title,
      prompt: args.prompt,
      upliftedPrompt: args.upliftedPrompt?.trim() ? args.upliftedPrompt : null,
      slaLimitMinutes: args.slaLimitMinutes ?? null,
      statusOverride: args.statusOverride ?? null,
    })
    .returning();
  if (!task) throw new Error("insertTaskWithThread: insert returned no rows");
  const statements: BatchItem<"sqlite">[] = [
    db.insert(schema.threadEntries).values({
      taskId: task.id,
      kind: "prompt",
      author: "user",
      body: args.prompt,
    }),
    ...args.waves.map((wave, i) =>
      db.insert(schema.waves).values({
        taskId: task.id,
        position: i + 1,
        title: wave.title,
        detail: wave.detail,
        status: wave.status,
      }),
    ),
  ];
  if (args.upliftedPrompt?.trim()) {
    statements.push(
      db.insert(schema.threadEntries).values({
        taskId: task.id,
        kind: "uplift",
        author: "agent",
        body: args.upliftedPrompt,
      }),
    );
  }
  const [first, ...rest] = statements;
  if (first) await db.batch([first, ...rest]);
  return task;
}

// The commission handoff wording. The status entry on a commissioned
// task's thread starts with COMMISSION_MARKER so recordCommissionPickup
// (and the client) can find the outstanding handoff; the body states
// plainly what the Space can and cannot do — the commission is a queued
// handoff record, never a dispatch that already happened.
const COMMISSION_MARKER = "Commissioned from the Harness — awaiting main-seat pickup";
const COMMISSION_HANDOFF_NOTE =
  "This commission is a handoff record, not a dispatch: Cosmo cannot spawn agents, so the commission is queued for the main seat to pick up. On pickup the main seat creates the tracked parent task, one tracked child per wave, and the programme state file. Nothing outside this Space has been created yet.";
const COMMISSION_PICKUP_MARKER = "Commission picked up by the main seat";

// The console's list views (ListView in client/src/App.tsx).
const SHELL_VIEWS = [
  "programmes", "board", "fleet", "telemetry", "search", "enterprise", "timeline",
  "anomalies", "dependencies", "approvals", "budgets", "digest", "verify",
  "decisions", "health", "bushealth", "bridges", "subscriptions", "patterns",
  "dashboards", "templates", "commands", "uplift", "ide", "api",
] as const;

// The only actions a non-owner may call: the redacted stakeholder views and
// static, build-time reference data. Everything else writes or returns host
// data, so a new action is owner-only until it is listed here.
const PEER_READABLE = [
  "getStatusPage",
  "getSubscriptionFeed",
  "getApiSurface",
  "getEventSchema",
  "getVendoredRegistries",
  "getBridgeStatus",
] as const;

// The Record constraint makes a renamed peer-readable action a type error.
function ownerOnlyByDefault<
  T extends ActionsModule & Record<(typeof PEER_READABLE)[number], ActionsModule[string]>,
>(actions: T): T {
  const peerReadable = new Set<string>(PEER_READABLE);
  return Object.fromEntries(
    Object.entries(actions).map(([name, action]) => [
      name,
      peerReadable.has(name)
        ? action
        : {
            ...action,
            handler: async (ctx: Ctx, args: unknown) => {
              requireOwnerPrincipal(ctx, name);
              return action.handler(ctx, args);
            },
          },
    ]),
  ) as T;
}

export const Actions = ownerOnlyByDefault({
  // — Console Unit 1: shell preferences on the data plane ——————————————————
  // The shell's own data (nav width, collapsed state, last view) lives in
  // Databend and its lifecycle flows over JetStream (server/src/plane.ts).
  // These actions never read or write the Space's SQLite store for prefs:
  // a down plane returns plane: "down" and the client keeps its session
  // state while saying so — honest degradation, no silent fallback.
  getShellPrefs: defineAction({
    description:
      "Reads the console shell preferences (nav width, collapsed state, last view) from the Databend data plane. Returns plane: down when the plane does not answer; prefs is null when no row exists yet.",
    request: z.object({}),
    response: z.object({
      plane: z.enum(["live", "down"]),
      prefs: z
        .object({ navWidth: z.number(), navCollapsed: z.boolean(), lastView: z.string() })
        .nullable(),
    }),
    async handler() {
      const r = await planeGetShellPrefs("owner");
      if (r.plane === "down") return { plane: "down" as const, prefs: null };
      return { plane: "live" as const, prefs: r.value };
    },
  }),

  saveShellPrefs: defineAction({
    description:
      "Writes the console shell preferences to Databend (DELETE + INSERT INTO omega_console.shell_prefs, one row per actor) and publishes harness.events.console.shell.prefs.updated to JetStream. Returns plane: down when either plane write fails; nothing is stored anywhere else.",
    request: z.object({
      navWidth: z.number().min(180).max(420),
      navCollapsed: z.boolean(),
      lastView: z.enum(SHELL_VIEWS),
    }),
    response: z.object({ plane: z.enum(["live", "down"]) }),
    async handler(_ctx, req) {
      const r = await planeSaveShellPrefs("owner", req);
      return { plane: r.plane };
    },
  }),

  listTasks: defineAction({
    description:
      "Lists every tracked task (programme) newest-activity first, with its status line and wave tick counts, so the agent can see what is running, blocked, waiting, or done.",
    request: z.object({}),
    response: z.object({ tasks: z.array(taskSummary) }),
    async handler(ctx) {
      const db = ctx.db<typeof schema>();
      const taskRows = await db
        .select()
        .from(schema.tasks)
        .orderBy(desc(schema.tasks.updatedAt));
      // F-69: wave and entry tallies are SQL aggregates (GROUP BY
      // task_id), and the only entry rows loaded are the currently
      // running tool calls — the whole entry log no longer lands in
      // memory on every poll to be counted in JS.
      const waveAggs = await fetchWaveAggregates(ctx);
      const entryAggs = await fetchEntryAggregates(ctx);
      const runningByTask = await fetchRunningCallsByTask(ctx);
      return {
        tasks: taskRows.map((task) => {
          const waveAgg = waveAggs.get(task.id) ?? emptyWaveAggregate(task.id);
          const entryAgg = entryAggs.get(task.id) ?? emptyEntryAggregate(task.id);
          const d = deriveStatusFromWaveAggregate(task.statusOverride, waveAgg);
          const lastActivity = lastActivityFromAggregate(task.updatedAt, entryAgg);
          const running = runningByTask.get(task.id);
          const current = running ? computeCurrentActivity([running]) : null;
          return {
            id: task.id,
            title: task.title,
            promptPreview:
              task.prompt.length > 140 ? `${task.prompt.slice(0, 140)}…` : task.prompt,
            status: d.status,
            statusManual: d.manual,
            statusLine: d.statusLine,
            waveTotal: d.total,
            wavesDone: d.done,
            wavesRunning: d.running,
            wavesBlocked: d.blocked,
            entryCount: entryAgg.entriesTotal,
            replyCount: entryAgg.repliesCount,
            createdAt: task.createdAt.toISOString(),
            updatedAt: task.updatedAt.toISOString(),
            lastActivityAt: lastActivity.toISOString(),
            currentActivity: current,
            slaLimitMinutes: task.slaLimitMinutes ?? null,
            liveness: computeLiveness(task, d.status, lastActivity, current),
            trackerSync: normalizeTrackerSync(task.trackerSync),
          };
        }),
      };
    },
  }),

  getRecentActivity: defineAction({
    description:
      "Returns the fleet's latest activity for the live ticker: the 30 most recent thread entries across all tasks of kinds tool_call, status, lane_action and edit (Wave 35), newest first, each with its task's id and title so the ticker can name the task, the tool or event, and its status. Computed at read time from the existing entry log; nothing is stored and no entries are created.",
    request: z.object({}),
    response: z.object({
      items: z.array(
        z.object({
          entryId: z.number(),
          taskId: z.number(),
          taskTitle: z.string(),
          kind: z.enum(["tool_call", "status", "lane_action", "edit"]),
          toolName: z.string().nullable(),
          toolStatus: z.enum(["ok", "error", "running"]).nullable(),
          summary: z.string(),
          createdAt: z.string(),
        }),
      ),
    }),
    async handler(ctx) {
      const db = ctx.db<typeof schema>();
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(inArray(schema.threadEntries.kind, ["tool_call", "status", "lane_action", "edit"]))
        .orderBy(desc(schema.threadEntries.id))
        .limit(30);
      const taskIds = [...new Set(entryRows.map((e) => e.taskId))];
      const taskRows =
        taskIds.length > 0
          ? await db
              .select({ id: schema.tasks.id, title: schema.tasks.title })
              .from(schema.tasks)
              .where(inArray(schema.tasks.id, taskIds))
          : [];
      const titleById = new Map(taskRows.map((t) => [t.id, t.title]));
      return {
        items: entryRows.map((e) => {
          const raw =
            e.kind === "tool_call" ? (e.callSummary ?? e.body) : e.body;
          return {
            entryId: e.id,
            taskId: e.taskId,
            taskTitle: titleById.get(e.taskId) ?? `Task #${e.taskId}`,
            kind: e.kind as "tool_call" | "status" | "lane_action" | "edit",
            toolName: e.toolName,
            toolStatus: e.toolStatus,
            summary: raw.length > 160 ? `${raw.slice(0, 160)}…` : raw,
            createdAt: e.createdAt.toISOString(),
          };
        }),
      };
    },
  }),

  getTask: defineAction({
    description:
      "Returns one task in full: the prompt, the uplifted prompt, its status, its waves in order, and the whole chat thread — prompt, uplift, tool calls with results, messages, status changes, and user replies — in the order they happened. Each entry carries its gate evidence attachments (possibly an empty list).",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({
      task: z.object({
        id: z.number(),
        title: z.string(),
        prompt: z.string(),
        upliftedPrompt: z.string().nullable(),
        status: taskStatus,
        statusManual: z.boolean(),
        statusLine: z.string(),
        createdAt: z.string(),
        updatedAt: z.string(),
        lastActivityAt: z.string(),
        currentActivity,
        slaLimitMinutes: z.number().nullable(),
        liveness,
        chain: chainState,
        trackerSync: trackerSync.nullable(),
      }),
      waves: z.array(waveOut),
      entries: z.array(entryWithEvidence),
    }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId))
        .orderBy(asc(schema.waves.position));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const evidenceRows = await db
        .select()
        .from(schema.evidence)
        .where(eq(schema.evidence.taskId, args.taskId))
        .orderBy(asc(schema.evidence.id));
      const d = deriveStatus(task, waveRows);
      const lastActivity = computeLastActivity(task, entryRows);
      const current = computeCurrentActivity(entryRows);
      return {
        task: {
          id: task.id,
          title: task.title,
          prompt: task.prompt,
          upliftedPrompt: task.upliftedPrompt,
          status: d.status,
          statusManual: d.manual,
          statusLine: d.statusLine,
          createdAt: task.createdAt.toISOString(),
          updatedAt: task.updatedAt.toISOString(),
          lastActivityAt: lastActivity.toISOString(),
          currentActivity: current,
          slaLimitMinutes: task.slaLimitMinutes ?? null,
          liveness: computeLiveness(task, d.status, lastActivity, current),
          chain: chainStateOf(task, entryRows),
          trackerSync: normalizeTrackerSync(task.trackerSync),
        },
        waves: waveRows.map((w) => ({
          id: w.id,
          position: w.position,
          title: w.title,
          detail: w.detail,
          status: w.status,
          blockReason: blockReasonForWave(w, entryRows, d.statusLine),
        })),
        entries: entryRows.map((e) => ({
          ...toEntryOut(e),
          evidence: evidenceRows.filter((ev) => ev.entryId === e.id).map(toEvidenceOut),
        })),
      };
    },
  }),

  getSparklines: defineAction({
    description:
      "Returns per-task call-rate and error-rate sparklines (Wave 22): for every task, two arrays of 12 bucketed counts computed at read time from the entry log over the task's active span — the time from its first tool call to its last tool call — split into 12 equal buckets. callCounts counts every tool-call entry per bucket; errorCounts counts only the entries whose toolStatus is error. The active span is used (rather than a fixed last-24h window) because programmes run for days and a fixed window would read empty for most of them. A task with fewer than two tool calls, or whose calls all share one instant, reports hasData false with zeroed buckets so the client renders a flat no-data line instead of an invented shape. Nothing is stored and no entries are created.",
    request: z.object({}),
    response: z.object({
      bucketCount: z.number(),
      basis: z.string(),
      tasks: z.array(
        z.object({
          taskId: z.number(),
          callCounts: z.array(z.number()),
          errorCounts: z.array(z.number()),
          hasData: z.boolean(),
          windowStart: z.string().nullable(),
          windowEnd: z.string().nullable(),
        }),
      ),
    }),
    async handler(ctx) {
      const db = ctx.db<typeof schema>();
      const BUCKETS = 12;
      const e = schema.threadEntries;
      const taskRows = await db.select({ id: schema.tasks.id }).from(schema.tasks);
      // F-69: the bucketing happens in SQL. A spans subquery computes
      // each task's active span (min/max call instant, call count) with
      // GROUP BY; the bucket query joins it back and computes each
      // call's bucket index from that span in the query itself,
      // returning one aggregated row per (task, bucket) instead of
      // every tool-call entry row.
      const spans = db
        .select({
          taskId: e.taskId,
          minTs: sql<number>`min(coalesce(${e.startedAt}, ${e.createdAt}))`.as("min_ts"),
          maxTs: sql<number>`max(coalesce(${e.startedAt}, ${e.createdAt}))`.as("max_ts"),
          callCount: sql<number>`count(*)`.as("call_count"),
        })
        .from(e)
        .where(eq(e.kind, "tool_call"))
        .groupBy(e.taskId)
        .as("call_spans");
      const spanRows = await db.select().from(spans);
      // Bucket index in SQL integer arithmetic: (ts - min) * BUCKETS
      // divided by the span with SQLite integer division, cast and
      // clamped to the last bucket. Whether that matches the JS
      // bucketing in ./logic (sparklineBuckets: float division, then
      // multiply, then floor) is NOT assumed — logic.test.ts runs this
      // exact expression shape through a real bun:sqlite query against
      // sparklineBuckets over edge and randomised cases and pins the
      // agreement (Wave 74.1 round 2, F-5). Change one side only with
      // the other, and let that test judge.
      const bucketExpr = sql<number>`min(${BUCKETS - 1}, cast((coalesce(${e.startedAt}, ${e.createdAt}) - ${spans.minTs}) * ${BUCKETS} / (${spans.maxTs} - ${spans.minTs}) as integer))`;
      const bucketRows = await db
        .select({
          taskId: e.taskId,
          bucket: bucketExpr,
          calls: sql<number>`count(*)`,
          errors: sql<number>`coalesce(sum(case when ${e.toolStatus} = 'error' then 1 else 0 end), 0)`,
        })
        .from(e)
        .innerJoin(spans, eq(e.taskId, spans.taskId))
        .where(
          and(
            eq(e.kind, "tool_call"),
            sql`${spans.maxTs} > ${spans.minTs}`,
            sql`${spans.callCount} >= 2`,
          ),
        )
        .groupBy(e.taskId, bucketExpr);
      // Boundary coercion as in fetchEntryAggregates (F-4): span and
      // bucket numerics may arrive as bigint/string from the driver.
      const spanByTask = new Map(
        spanRows.map((s) => [
          s.taskId,
          { taskId: s.taskId, minTs: Number(s.minTs), maxTs: Number(s.maxTs), callCount: Number(s.callCount) },
        ]),
      );
      const bucketsByTask = new Map<number, { calls: number[]; errors: number[] }>();
      for (const row of bucketRows) {
        const entry = bucketsByTask.get(row.taskId) ?? {
          calls: Array.from({ length: BUCKETS }, () => 0),
          errors: Array.from({ length: BUCKETS }, () => 0),
        };
        const bucket = Number(row.bucket);
        if (bucket >= 0 && bucket < BUCKETS) {
          entry.calls[bucket] = Number(row.calls);
          entry.errors[bucket] = Number(row.errors);
        }
        bucketsByTask.set(row.taskId, entry);
      }
      const zeros = () => Array.from({ length: BUCKETS }, () => 0);
      return {
        bucketCount: BUCKETS,
        basis: "active-span",
        tasks: taskRows.map((task) => {
          const span = spanByTask.get(task.id);
          if (!span || span.callCount < 2 || span.maxTs <= span.minTs) {
            return {
              taskId: task.id,
              callCounts: zeros(),
              errorCounts: zeros(),
              hasData: false,
              windowStart: span ? new Date(span.minTs).toISOString() : null,
              windowEnd: span ? new Date(span.maxTs).toISOString() : null,
            };
          }
          const buckets = bucketsByTask.get(task.id);
          return {
            taskId: task.id,
            callCounts: buckets?.calls ?? zeros(),
            errorCounts: buckets?.errors ?? zeros(),
            hasData: true,
            windowStart: new Date(span.minTs).toISOString(),
            windowEnd: new Date(span.maxTs).toISOString(),
          };
        }),
      };
    },
  }),

  getTelemetry: defineAction({
    description:
      "Returns cost and capacity telemetry computed at read time from the entry log: with a taskId it returns that one task's telemetry; without a taskId it returns fleet telemetry — per-task telemetry for every task plus fleet totals. Nothing is stored and no entries are created. gateScore and tokenSpend are always null because there is no structured source for them.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: telemetryResponse,
    handler: async (ctx, args): Promise<TelemetryResponse> => {
      const db = ctx.db<typeof schema>();
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
        const waveRows = await db
          .select()
          .from(schema.waves)
          .where(eq(schema.waves.taskId, args.taskId));
        const entryRows = await db
          .select()
          .from(schema.threadEntries)
          .where(eq(schema.threadEntries.taskId, args.taskId));
        return {
          task: computeTaskTelemetry(task, waveRows, entryRows),
          fleet: null,
        };
      }
      const taskRows = await db
        .select()
        .from(schema.tasks)
        .orderBy(desc(schema.tasks.updatedAt));
      // F-69: fleet telemetry is built from the SQL aggregates, not
      // from loading every wave and entry row into memory.
      const waveAggs = await fetchWaveAggregates(ctx);
      const entryAggs = await fetchEntryAggregates(ctx);
      const tasks = taskRows.map((task) =>
        computeTaskTelemetryFromAggregate(
          task,
          waveAggs.get(task.id) ?? emptyWaveAggregate(task.id),
          entryAggs.get(task.id) ?? emptyEntryAggregate(task.id),
        ),
      );
      return {
        task: null,
        fleet: {
          tasks,
          totals: computeFleetTotalsFromAggregates(taskRows.length, waveAggs, entryAggs),
        },
      };
    },
  }),

  getFleetHealth: defineAction({
    description:
      "Returns fleet health for every task, computed at read time with nothing stored: status, wave counts, a 0–100 health score with its full penalty breakdown (blocked −40, stalled −25 / feed-dark −10 for running tasks, −20 × tool-call error rate, tracker conflict −10; done tasks score 100), block age for blocked tasks with the basis it was derived from, wave velocity per day, and an estimated days-to-finish (etaDays) that callers must label as an estimate.",
    request: z.object({}),
    response: z.object({ rows: z.array(fleetHealthRow) }),
    async handler(ctx) {
      const db = ctx.db<typeof schema>();
      const taskRows = await db
        .select()
        .from(schema.tasks)
        .orderBy(desc(schema.tasks.updatedAt));
      // F-69: fleet health is built from the SQL aggregates plus two
      // filtered subsets — running tool calls, and status entries of
      // currently-blocked tasks only (block-age derivation parses
      // status bodies; nothing else needs entry rows).
      const waveAggs = await fetchWaveAggregates(ctx);
      const entryAggs = await fetchEntryAggregates(ctx);
      const runningByTask = await fetchRunningCallsByTask(ctx);
      const now = new Date();
      const derived = taskRows.map((task) => ({
        task,
        d: deriveStatusFromWaveAggregate(
          task.statusOverride,
          waveAggs.get(task.id) ?? emptyWaveAggregate(task.id),
        ),
      }));
      const blockedIds = derived
        .filter((r) => r.d.status === "blocked")
        .map((r) => r.task.id);
      const statusEntriesByTask = new Map<number, EntryRow[]>();
      if (blockedIds.length > 0) {
        const statusRows = await db
          .select()
          .from(schema.threadEntries)
          .where(
            and(
              eq(schema.threadEntries.kind, "status"),
              inArray(schema.threadEntries.taskId, blockedIds),
            ),
          );
        for (const row of statusRows) {
          const list = statusEntriesByTask.get(row.taskId) ?? [];
          list.push(row);
          statusEntriesByTask.set(row.taskId, list);
        }
      }
      return {
        rows: derived.map(({ task, d }) => {
          const entryAgg = entryAggs.get(task.id) ?? emptyEntryAggregate(task.id);
          const running = runningByTask.get(task.id);
          return buildFleetHealthRow(
            task,
            d,
            lastActivityFromAggregate(task.updatedAt, entryAgg),
            running ? computeCurrentActivity([running]) : null,
            toolCallStatsFromAggregate(entryAgg),
            statusEntriesByTask.get(task.id) ?? [],
            now,
          );
        }),
      };
    },
  }),

  getAnomalies: defineAction({
    description:
      "Returns anomaly flags computed at read time from the entry log (nothing stored, no fabricated statistics), per task and fleet-wide, each with the numbers behind it and evidence entry ids: (a) failing call types — a toolName whose error rate over its last 20 completed calls is at least 25% with at least 4 calls; (b) velocity halving — a running task whose entries in the last 24h are less than half its prior-24h count (only flagged when both windows have data); (c) error-rate spike — a task whose last-24h error rate exceeds its all-time error rate by at least 15 points with at least 5 calls in the window; (d) long-running calls — tool calls still running past 2x the task's median completed-call duration, or past 1h when no median exists. With taskId, only that task's anomalies (plus fleet anomalies evidenced in it) are returned.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: anomaliesResponse,
    handler: async (ctx, args): Promise<AnomaliesResponse> => {
      const db = ctx.db<typeof schema>();
      if (args.taskId !== undefined) {
        const [task] = await db.select().from(schema.tasks).where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db.select().from(schema.threadEntries).orderBy(asc(schema.threadEntries.id));
      return computeAnomalies(taskRows, waveRows, entryRows, new Date(), args.taskId);
    },
  }),

  getDependencyGraph: defineAction({
    description:
      "Returns the programme dependency graph derived ONLY from evidenced blocking relationships: nodes are tasks with their derived status; an edge A -> B (A depends on B) exists only where a blocked/status entry, a task prompt/uplift, a trackerSync record, or an entry referencing another task's known Linear issue id in a dependency or blocked context explicitly names B alongside a dependency statement ('waits on', 'blocked on', 'depends on', 'blocked by', 'waiting for') or, for status entries, in a blocked context. A bare mention of another task or its issue id with no dependency or blocked context creates no edge. Every edge carries its evidence entry id (null only for trackerSync-derived edges) and an excerpt. Where no evidenced edge exists there is no edge. Also returns, for each blocked task, the transitive list of tasks that depend on it (downstream impact). Computed at read time; nothing is stored.",
    request: z.object({}),
    response: dependencyGraphResponse,
    handler: async (ctx): Promise<DependencyGraphResponse> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db.select().from(schema.threadEntries).orderBy(asc(schema.threadEntries.id));
      return computeDependencyGraph(taskRows, waveRows, entryRows, new Date());
    },
  }),

  getTaskAtTime: defineAction({
    description:
      "Reconstructs one task's state at a past moment (ISO timestamp `at`) from its thread entries and wave records: each wave's status at that time (or 'unknown' where its change time cannot be derived), the task status at that time, and the entries that existed up to that moment (count plus the last entry before the timestamp). Computed at read time; nothing is stored.",
    request: z.object({
      taskId: z.number().int().positive(),
      at: z.string().trim().min(1).max(64),
    }),
    response: taskAtTimeResponse,
    handler: async (ctx, args): Promise<TaskAtTimeResponse> => {
      const at = new Date(args.at);
      if (Number.isNaN(at.getTime())) throw new Error("That time could not be read — use an ISO timestamp.");
      const db = ctx.db<typeof schema>();
      const [task] = await db.select().from(schema.tasks).where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId))
        .orderBy(asc(schema.waves.position));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      return computeTaskAtTime(task, waveRows, entryRows, at);
    },
  }),

  diffFleet: defineAction({
    description:
      "Reports what changed across the whole fleet between two ISO timestamps: waves ticked (transitions to done), tasks whose derived status changed (from → to), entries added per task, and tool calls completed or failed in the window. Computed from entry timestamps at read time; nothing is stored.",
    request: z.object({
      from: z.string().trim().min(1).max(64),
      to: z.string().trim().min(1).max(64),
    }),
    response: z.object({ diff: fleetDiff }),
    handler: async (ctx, args): Promise<{ diff: FleetDiff }> => {
      const from = new Date(args.from);
      const to = new Date(args.to);
      if (Number.isNaN(from.getTime()) || Number.isNaN(to.getTime())) {
        throw new Error("Those times could not be read — use ISO timestamps.");
      }
      if (to.getTime() <= from.getTime()) throw new Error("The end time must be after the start time.");
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const allWaves = await db.select().from(schema.waves);
      const allEntries = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      return { diff: computeFleetDiff(taskRows, allWaves, allEntries, from, to) };
    },
  }),

  queryEntries: defineAction({
    description:
      "Answers a plain-English question from the entry data with a small set of honestly implemented intents: which tasks are blocked and why, what landed today, which calls failed, and what changed since a time phrase (yesterday / last week / today / last hour). Any other question is answered by keyword evidence search and is plainly labelled as not understood as a query. Every answer cites entry ids as evidence.",
    request: z.object({ question: z.string().trim().min(1).max(500) }),
    response: queryResponse,
    handler: async (ctx, args): Promise<QueryResponse> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const allWaves = await db.select().from(schema.waves);
      const allEntries = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      const now = new Date();
      const q = args.question.toLowerCase();
      const toEvidence = (e: EntryRow): QueryEvidence => ({
        entryId: e.id,
        taskId: e.taskId,
        taskTitle: titles.get(e.taskId) ?? "Task",
        kind: e.kind,
        createdAt: e.createdAt.toISOString(),
        excerpt: excerptOf(e.callSummary && e.kind === "tool_call" ? `${e.toolName ?? "tool"} — ${e.body}` : e.body),
      });

      // Intent: what changed since <phrase> — delegate to diff logic.
      if (q.includes("what changed") || q.includes("what's changed") || q.includes("changed since")) {
        const from = parseSincePhrase(q, now) ?? new Date(now.getTime() - 86400000);
        const diff = computeFleetDiff(taskRows, allWaves, allEntries, from, now);
        const evIds = new Set<number>();
        const evidence: QueryEvidence[] = [];
        const pushEv = (entryId: number) => {
          if (evIds.has(entryId)) return;
          const e = allEntries.find((x) => x.id === entryId);
          if (!e) return;
          evIds.add(entryId);
          evidence.push(toEvidence(e));
        };
        for (const w of diff.wavesTicked) pushEv(w.entryId);
        for (const s of diff.statusChanges) for (const id of s.evidenceEntryIds) pushEv(id);
        for (const t of diff.toolCallItems) pushEv(t.entryId);
        const answer =
          `Between ${diff.from} and ${diff.to}: ${diff.wavesTicked.length} wave${diff.wavesTicked.length === 1 ? "" : "s"} ticked, ` +
          `${diff.statusChanges.length} task${diff.statusChanges.length === 1 ? "" : "s"} changed status, ` +
          `${diff.totalEntriesAdded} entr${diff.totalEntriesAdded === 1 ? "y" : "ies"} added, ` +
          `${diff.toolCallsCompleted} tool calls completed and ${diff.toolCallsFailed} failed.` +
          (diff.wavesTicked.length > 0
            ? ` Ticked: ${diff.wavesTicked.map((w) => `${w.taskTitle} — Wave ${w.position} (${w.waveTitle})`).join("; ")}.`
            : "") +
          (diff.statusChanges.length > 0
            ? ` Status changes: ${diff.statusChanges.map((s) => `${s.taskTitle}: ${s.fromStatus} → ${s.toStatus}`).join("; ")}.`
            : "");
        return {
          question: args.question,
          intent: "changed_since",
          understood: true,
          answer,
          evidence: evidence.slice(0, 30),
          range: { from: diff.from, to: diff.to },
          diff,
        };
      }

      // Intent: blocked tasks and why.
      if (q.includes("blocked") || q.includes("blocker") || q.includes("stuck")) {
        const evidence: QueryEvidence[] = [];
        const lines: string[] = [];
        for (const task of taskRows) {
          const taskWaves = allWaves.filter((w) => w.taskId === task.id);
          const taskEntries = allEntries.filter((e) => e.taskId === task.id);
          const d = deriveStatus(task, taskWaves);
          if (d.status !== "blocked") continue;
          const blockedEntry =
            [...taskEntries]
              .reverse()
              .find((e) => e.kind === "status" && e.body.toLowerCase().includes("blocked")) ??
            [...taskEntries].reverse().find((e) => e.kind === "update") ??
            taskEntries[taskEntries.length - 1];
          const why = blockedEntry ? excerptOf(blockedEntry.body, 200) : "No reason recorded in the thread.";
          lines.push(`${task.title} — ${d.statusLine}. Latest block record: ${why}`);
          if (blockedEntry) evidence.push(toEvidence(blockedEntry));
        }
        const answer =
          lines.length > 0
            ? `${lines.length} task${lines.length === 1 ? " is" : "s are"} currently blocked. ${lines.join(" ")}`
            : "No tasks are currently blocked.";
        return { question: args.question, intent: "blocked", understood: true, answer, evidence, range: null, diff: null };
      }

      // Intent: what landed today.
      if (
        q.includes("landed today") ||
        q.includes("done today") ||
        q.includes("completed today") ||
        q.includes("finished today") ||
        (q.includes("today") && (q.includes("landed") || q.includes("done") || q.includes("shipped") || q.includes("completed")))
      ) {
        const from = startOfLocalDay(now);
        const diff = computeFleetDiff(taskRows, allWaves, allEntries, from, now);
        const evidence: QueryEvidence[] = [];
        const seen = new Set<number>();
        for (const w of diff.wavesTicked) {
          const e = allEntries.find((x) => x.id === w.entryId);
          if (e && !seen.has(e.id)) { seen.add(e.id); evidence.push(toEvidence(e)); }
        }
        for (const s of diff.statusChanges.filter((x) => x.toStatus === "done")) {
          for (const id of s.evidenceEntryIds) {
            const e = allEntries.find((x) => x.id === id);
            if (e && !seen.has(e.id)) { seen.add(e.id); evidence.push(toEvidence(e)); }
          }
        }
        const doneTasks = diff.statusChanges.filter((x) => x.toStatus === "done");
        const answer =
          diff.wavesTicked.length === 0 && doneTasks.length === 0
            ? `Nothing has landed since local midnight (${from.toISOString()}): no waves were ticked and no tasks completed in that window.`
            : `Since local midnight: ${diff.wavesTicked.length} wave${diff.wavesTicked.length === 1 ? "" : "s"} ticked` +
              (diff.wavesTicked.length > 0 ? ` (${diff.wavesTicked.map((w) => `${w.taskTitle} — Wave ${w.position}`).join("; ")})` : "") +
              ` and ${doneTasks.length} task${doneTasks.length === 1 ? "" : "s"} completed` +
              (doneTasks.length > 0 ? ` (${doneTasks.map((t) => t.taskTitle).join("; ")})` : "") + `.`;
        return {
          question: args.question,
          intent: "landed_today",
          understood: true,
          answer,
          evidence,
          range: { from: from.toISOString(), to: now.toISOString() },
          diff,
        };
      }

      // Intent: which calls failed.
      if (q.includes("fail") || q.includes("error") && q.includes("call")) {
        const failed = allEntries
          .filter((e) => e.kind === "tool_call" && e.toolStatus === "error")
          .sort((a, b) => b.id - a.id)
          .slice(0, 20);
        const evidence = failed.map(toEvidence);
        const answer =
          failed.length === 0
            ? "No failed tool calls are recorded."
            : `${failed.length} failed tool call${failed.length === 1 ? "" : "s"} (most recent first): ` +
              failed.map((e) => `${titles.get(e.taskId) ?? "Task"} — ${e.toolName ?? "tool"} (entry #${e.id})`).join("; ") + ".";
        return { question: args.question, intent: "failed_calls", understood: true, answer, evidence, range: null, diff: null };
      }

      // Fallback: keyword evidence — plainly not understood as a query.
      const stopwords = new Set(["what", "which", "when", "where", "who", "how", "many", "much", "the", "a", "an", "is", "are", "was", "were", "did", "do", "does", "show", "me", "tell", "about", "please", "this", "that", "with", "from", "have", "has", "been", "were", "whats"]);
      const tokens = q
        .replace(/[^a-z0-9\s]/g, " ")
        .split(/\s+/)
        .filter((t) => t.length >= 3 && !stopwords.has(t));
      const scored: { e: EntryRow; score: number }[] = [];
      for (const e of allEntries) {
        const hay = `${e.body} ${e.callSummary ?? ""} ${e.toolName ?? ""}`.toLowerCase();
        let score = 0;
        for (const t of tokens) if (hay.includes(t)) score += 1;
        if (score > 0) scored.push({ e, score });
      }
      scored.sort((a, b) => b.score - a.score || b.e.id - a.e.id);
      const top = scored.slice(0, 20);
      const evidence = top.map(({ e }) => toEvidence(e));
      const answer =
        top.length === 0
          ? "This question was answered by keyword evidence, not understood as a query — and no entries matched its keywords, so there is no evidence to cite."
          : `This question was answered by keyword evidence, not understood as a query. The ${top.length} closest matching entr${top.length === 1 ? "y is" : "ies are"} cited below as evidence.`;
      return { question: args.question, intent: "keyword_evidence", understood: false, answer, evidence, range: null, diff: null };
    },
  }),

  searchEntries: defineAction({
    description:
      "Case-insensitive substring search over thread entry body, callSummary and toolName across all tasks (or one task when taskId is given), newest first, with optional kind and toolStatus filters. Returns each match with its task context and a short excerpt around the match.",
    request: z.object({
      query: z.string().trim().min(1).max(300),
      taskId: z.number().int().positive().optional(),
      kind: entryKind.optional(),
      toolStatus: z.enum(["ok", "error", "running"]).optional(),
      limit: z.number().int().positive().max(200).default(50),
    }),
    response: z.object({
      results: z.array(searchResult),
      total: z.number(),
      query: z.string(),
    }),
    handler: async (ctx, args): Promise<{ results: SearchResult[]; total: number; query: string }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks);
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      const allEntries = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(desc(schema.threadEntries.id));
      const q = args.query.toLowerCase();
      const filtered = allEntries
        .filter((e) => args.taskId === undefined || e.taskId === args.taskId)
        .filter((e) => args.kind === undefined || e.kind === args.kind)
        .filter((e) => args.toolStatus === undefined || e.toolStatus === args.toolStatus);
      const matches: SearchResult[] = [];
      let total = 0;
      for (const e of filtered) {
        const bodyHit = makeExcerpt(e.body, q);
        const summaryHit = e.callSummary ? makeExcerpt(e.callSummary, q) : { excerpt: "", matched: false };
        const toolHit = e.toolName ? makeExcerpt(e.toolName, q) : { excerpt: "", matched: false };
        let excerpt = "";
        let matchedField: SearchResult["matchedField"] | null = null;
        if (bodyHit.matched) {
          excerpt = bodyHit.excerpt;
          matchedField = "body";
        } else if (summaryHit.matched) {
          excerpt = summaryHit.excerpt;
          matchedField = "callSummary";
        } else if (toolHit.matched) {
          excerpt = toolHit.excerpt;
          matchedField = "toolName";
        }
        if (matchedField === null) continue;
        total += 1;
        if (matches.length < args.limit) {
          matches.push({
            taskId: e.taskId,
            taskTitle: titles.get(e.taskId) ?? "Task",
            entryId: e.id,
            kind: e.kind,
            toolName: e.toolName,
            toolStatus: e.toolStatus,
            createdAt: e.createdAt.toISOString(),
            excerpt,
            matchedField,
          });
        }
      }
      return { results: matches, total, query: args.query };
    },
  }),

  saveSearchFilter: defineAction({
    description:
      "Saves a named global-search filter (query plus optional task, kind and toolStatus refinements) so it can be re-run from the search UI.",
    request: z.object({
      name: z.string().trim().min(1).max(120),
      query: z.string().trim().min(1).max(300),
      taskId: z.number().int().positive().nullable().optional(),
      kind: entryKind.nullable().optional(),
      toolStatus: z.enum(["ok", "error", "running"]).nullable().optional(),
    }),
    response: z.object({ filter: searchFilterOut }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      // A filter pinned to a task must name a task that exists (PR #135
      // review F-17) — the same existence gate as the other writers.
      if (args.taskId !== undefined && args.taskId !== null) {
        await assertTaskExists(ctx, args.taskId);
      }
      const [row] = await db
        .insert(schema.searchFilters)
        .values({
          name: args.name,
          query: args.query,
          taskId: args.taskId ?? null,
          kind: args.kind ?? null,
          toolStatus: args.toolStatus ?? null,
        })
        .returning();
      if (!row) throw new Error("saveSearchFilter: insert returned no rows");
      ctx.invalidateQueries({ queryKeys: [["search-filters"]] });
      return {
        filter: {
          id: row.id,
          name: row.name,
          query: row.query,
          taskId: row.taskId,
          kind: row.kind,
          toolStatus: row.toolStatus,
          createdAt: row.createdAt.toISOString(),
        },
      };
    },
  }),

  listSearchFilters: defineAction({
    description:
      "Lists every saved search filter, newest first, for the search UI.",
    request: z.object({}),
    response: z.object({ filters: z.array(searchFilterOut) }),
    handler: async (ctx): Promise<{ filters: SearchFilterOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.searchFilters)
        .orderBy(desc(schema.searchFilters.id));
      return {
        filters: rows.map((row) => ({
          id: row.id,
          name: row.name,
          query: row.query,
          taskId: row.taskId,
          kind: row.kind,
          toolStatus: row.toolStatus,
          createdAt: row.createdAt.toISOString(),
        })),
      };
    },
  }),

  deleteSearchFilter: defineAction({
    description: "Deletes one saved search filter by id.",
    request: z.object({ filterId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      await db
        .delete(schema.searchFilters)
        .where(eq(schema.searchFilters.id, args.filterId));
      ctx.invalidateQueries({ queryKeys: [["search-filters"]] });
      return { ok: true };
    },
  }),

  createTask: defineAction({
    description:
      "Starts tracking a new prompt end-to-end: creates the task card, opens its thread with the user's prompt and the uplifted prompt, and lays out the wave TODO (each wave starts running unless a status is given).",
    request: z.object({
      title: z.string().trim().min(1).max(160),
      prompt: z.string().trim().min(1).max(8000),
      upliftedPrompt: z.string().trim().max(12000).optional(),
      slaLimitMinutes: z.number().int().positive().max(10080).nullable().optional(),
      waves: z
        .array(
          z.object({
            title: z.string().trim().min(1).max(200),
            detail: z.string().trim().max(1000).default(""),
            status: waveStatus.default("running"),
          }),
        )
        .min(1)
        .max(30),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const task = await insertTaskWithThread(ctx, args);
      await emitEvent(ctx, task.id, "task.created", {
        taskId: task.id,
        title: args.title,
        waveCount: args.waves.length,
      });
      invalidateTask(ctx, task.id);
      return { id: task.id };
    },
  }),

  commissionTask: defineAction({
    description:
      "Commissions a new programme from inside the Space (Wave 35): creates the task with its waves (pending, task held at WAITING) through the same creation machinery as createTask, then records the lane assignment / handoff — a status entry on the new task's thread stating plainly that the Space cannot spawn agents and that the commission is queued for the main seat to pick up (the main seat creates the tracked parent, one tracked child per wave, and the programme state file), plus a task.commissioned bus event carrying the task id, prompt and wave count. The Space creates nothing outside itself: the thread entry and the bus event ARE the handoff.",
    request: z.object({
      title: z.string().trim().max(160).optional(),
      prompt: z.string().trim().min(1).max(8000),
      upliftedPrompt: z.string().trim().max(12000).optional(),
      waves: z
        .array(
          z.object({
            title: z.string().trim().min(1).max(200),
            detail: z.string().trim().max(1000).default(""),
          }),
        )
        .min(1)
        .max(30),
    }),
    response: z.object({ id: z.number(), handoffEntryId: z.number() }),
    async handler(ctx, args) {
      // A commission is a host-executed work order (PR #135 review
      // F-84): creating one is an owner act, like the terminal queue.
      const firstLine = args.prompt.split("\n").map((l) => l.trim()).find((l) => l.length > 0) ?? "Commissioned programme";
      const title = args.title?.trim() ? args.title.trim() : firstLine.slice(0, 160);
      const task = await insertTaskWithThread(ctx, {
        title,
        prompt: args.prompt,
        upliftedPrompt: args.upliftedPrompt,
        statusOverride: "waiting",
        waves: args.waves.map((w) => ({ title: w.title, detail: w.detail, status: "pending" as WaveStatus })),
      });
      const handoffEntryId = await appendEntry(ctx, {
        taskId: task.id,
        kind: "status",
        author: "system",
        body: `${COMMISSION_MARKER}. ${COMMISSION_HANDOFF_NOTE}`,
      });
      await emitEvent(ctx, task.id, "task.created", {
        taskId: task.id,
        title,
        waveCount: args.waves.length,
      });
      await emitEvent(ctx, task.id, "task.commissioned", {
        taskId: task.id,
        title,
        prompt: args.prompt,
        waveCount: args.waves.length,
        handoffEntryId,
        pickupState: "awaiting-pickup",
        note: COMMISSION_HANDOFF_NOTE,
      });
      invalidateTask(ctx, task.id);
      return { id: task.id, handoffEntryId };
    },
  }),

  recordCommissionPickup: defineAction({
    description:
      "Records the main seat's pickup of a task commissioned from the Space (Wave 35): appends a status entry marking the commission picked up (by whom, with an optional note), clears the task's WAITING hold so its status derives from its waves again, and emits a task.picked_up bus event. Fails when the task has no outstanding commission handoff — a pickup is only recorded against a real commission.",
    request: z.object({
      taskId: z.number().int().positive(),
      pickedUpBy: z.string().trim().min(1).max(200),
      note: z.string().trim().max(1000).default(""),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      // A pickup closes the owner's commission handoff and clears the
      // WAITING hold (PR #135 review F-78): owner-gated, and the
      // attribution is flattened to one line before it lands in an
      // entry or an event payload.
      const pickedUpBy = args.pickedUpBy.replace(/[\u0000-\u001f\u007f]+/g, " ");
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const entries = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const handoffIdx = entries.findIndex(
        (e) => e.kind === "status" && e.body.startsWith(COMMISSION_MARKER),
      );
      if (handoffIdx < 0) {
        throw new Error("This task has no commission handoff to pick up — it was not commissioned from the Space.");
      }
      const alreadyPickedUp = entries
        .slice(handoffIdx + 1)
        .some((e) => e.kind === "status" && e.body.startsWith(COMMISSION_PICKUP_MARKER));
      if (alreadyPickedUp) {
        throw new Error("This commission has already been picked up.");
      }
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "status",
        author: "system",
        body: `${COMMISSION_PICKUP_MARKER} — picked up by ${pickedUpBy}.${args.note ? ` ${args.note}` : ""}`,
      });
      if (task.statusOverride === "waiting") {
        await db
          .update(schema.tasks)
          .set({ statusOverride: null, updatedAt: new Date() })
          .where(eq(schema.tasks.id, args.taskId));
      }
      await emitEvent(ctx, args.taskId, "task.picked_up", {
        taskId: args.taskId,
        pickedUpBy,
        entryId: id,
        note: args.note,
      });
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  recordEditEvent: defineAction({
    description:
      "Records a code edit made by the working session into a task's thread (Wave 35): appends a first-class edit entry (kind 'edit') whose callSummary is the edited file's path and whose body is the summary followed by the unified diff when one is given. The entry joins the task's Wave 4 audit hash chain like any other appended entry, and an edit.recorded bus event is emitted. The Space has no file-system access — edits are recorded by Muse sessions via this contract, exactly like terminal results in Wave 34, so the thread shows edits live-as-reported.",
    request: z.object({
      taskId: z.number().int().positive(),
      filePath: z.string().trim().min(1).max(500),
      summary: z.string().trim().min(1).max(1000),
      diffText: z.string().max(20000).default(""),
      recordedBy: z.string().trim().min(1).max(200),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select({ id: schema.tasks.id })
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const diff = args.diffText.trim();
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "edit",
        author: "agent",
        body: diff ? `${args.summary}\n\n${diff}` : args.summary,
        toolName: "edit",
        toolStatus: "ok",
        callSummary: args.filePath,
      });
      await emitEvent(ctx, args.taskId, "edit.recorded", {
        taskId: args.taskId,
        entryId: id,
        filePath: args.filePath,
        recordedBy: args.recordedBy,
        hasDiff: diff.length > 0,
      });
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  postReply: defineAction({
    description:
      "Posts the user's reply into a task's thread from inside the Space; the reply persists as a thread entry the agent can read back. In the same operation the reply is emitted on the event bus as an owner.reply_received event (taskId, replyEntryId, excerpt), so it is a first-class bus event the moment it lands.",
    request: z.object({
      taskId: z.number().int().positive(),
      body: z.string().trim().min(1).max(8000),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      // An owner reply may only be posted by an owner principal
      // (PR #135 review F-34): the entry is rendered as the owner
      // speaking and routed to the owning lane as one, so the author
      // stamp must be earned by the verified caller, never assumed.
      const principal = requireOwnerPrincipal(ctx, "postReply");
      await assertTaskExists(ctx, args.taskId);
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "reply",
        author: "user",
        body: args.body,
      });
      await emitEvent(ctx, args.taskId, "owner.reply_received", {
        taskId: args.taskId,
        replyEntryId: id,
        excerpt: args.body.slice(0, 200),
        viaDelegation: principal.delegated,
      });
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  logToolCall: defineAction({
    description:
      "Logs a tool call into a task's thread with a two-phase lifecycle: call with toolStatus 'running' (and optional summary of what it was called with) to create the running entry and get its id back; call again with that id as callId plus the result body and final toolStatus (ok/error) to complete the SAME entry with duration. A one-shot call without callId and with ok/error still works as before. Optional attribution (seat, sessionId, model) is stored on the entry exactly as given; calls logged without it read as unattributed — attribution is never guessed or backfilled.",
    request: z.object({
      taskId: z.number().int().positive(),
      toolName: z.string().trim().min(1).max(120).optional(),
      body: z.string().trim().min(1).max(12000).optional(),
      summary: z.string().trim().max(2000).optional(),
      toolStatus: z.enum(["ok", "error", "running"]).default("ok"),
      callId: z.number().int().positive().optional(),
      durationMs: z.number().int().nonnegative().max(86400000).optional(),
      ...attributionFields,
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      await assertTaskExists(ctx, args.taskId);
      const now = new Date();
      // Completion path: update the running entry in place.
      if (args.callId !== undefined) {
        const [existing] = await db
          .select()
          .from(schema.threadEntries)
          .where(eq(schema.threadEntries.id, args.callId));
        if (!existing || existing.taskId !== args.taskId || existing.kind !== "tool_call") {
          throw new Error("That tool call no longer exists.");
        }
        if (args.toolStatus === "running") throw new Error("A completion must be ok or error.");
        // Only a running call can be completed (PR #135 review F-13):
        // re-completing a finished call would rewrite its recorded
        // result and re-seal the chain over the rewrite, silently
        // falsifying completed history. The update itself is
        // conditional on the row still being running, so the check and
        // the write are one atomic step.
        if (existing.toolStatus !== "running") {
          throw new Error("That tool call is already completed — a completed call cannot be completed again.");
        }
        const started = existing.startedAt ?? existing.createdAt;
        const [updatedCall] = await db
          .update(schema.threadEntries)
          .set({
            body: args.body ?? existing.body,
            toolName: args.toolName ?? existing.toolName,
            callSummary: args.summary ?? existing.callSummary,
            seat: args.seat ?? existing.seat,
            sessionId: args.sessionId ?? existing.sessionId,
            model: args.model ?? existing.model,
            toolStatus: args.toolStatus,
            completedAt: now,
            durationMs: args.durationMs ?? Math.max(0, now.getTime() - started.getTime()),
            heartbeatAt: now,
          })
          .where(
            and(
              eq(schema.threadEntries.id, args.callId),
              eq(schema.threadEntries.toolStatus, "running"),
            ),
          )
          .returning();
        if (!updatedCall) {
          throw new Error("That tool call is already completed — a completed call cannot be completed again.");
        }
        // Completion rewrites hash inputs (body / toolName / toolStatus):
        // re-seal this entry and everything chained after it.
        await resealFromEntry(ctx, args.taskId, args.callId);
        await emitEvent(ctx, args.taskId, "call.completed", {
          taskId: args.taskId,
          entryId: args.callId,
          toolName: args.toolName ?? existing.toolName,
          toolStatus: args.toolStatus,
          durationMs: args.durationMs ?? Math.max(0, now.getTime() - started.getTime()),
        });
        await touchTask(ctx, args.taskId);
        invalidateTask(ctx, args.taskId);
        return { id: args.callId };
      }
      // Creation path.
      if (!args.toolName) throw new Error("Name the tool that was called.");
      if (!args.body && !args.summary) throw new Error("Describe the tool call.");
      const isRunning = args.toolStatus === "running";
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "tool_call",
        author: "agent",
        body: args.body ?? args.summary ?? "",
        toolName: args.toolName,
        toolStatus: args.toolStatus,
        callSummary: args.summary ?? null,
        seat: args.seat ?? null,
        sessionId: args.sessionId ?? null,
        model: args.model ?? null,
        startedAt: now,
        completedAt: isRunning ? null : now,
        // An unsupplied one-shot duration is null — "no duration
        // recorded" (PR #135 review F-40) — never 0, which stats
        // would read as a real 0ms call.
        durationMs: isRunning ? null : (args.durationMs ?? null),
        heartbeatAt: now,
      });
      if (isRunning) {
        await emitEvent(ctx, args.taskId, "call.started", {
          taskId: args.taskId,
          entryId: id,
          toolName: args.toolName,
          summary: args.summary ?? null,
        });
      } else {
        await emitEvent(ctx, args.taskId, "call.completed", {
          taskId: args.taskId,
          entryId: id,
          toolName: args.toolName,
          toolStatus: args.toolStatus,
          durationMs: args.durationMs ?? 0,
        });
      }
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  startToolCall: defineAction({
    description:
      "Starts a realtime tool call under a task: creates its thread entry in the running state with a started-at timestamp and the call summary, and returns the entry id to complete later with completeToolCall (or logToolCall with callId). Optional attribution (seat, sessionId, model) is stored on the entry exactly as given; a call started without it reads as unattributed.",
    request: z.object({
      taskId: z.number().int().positive(),
      toolName: z.string().trim().min(1).max(120),
      summary: z.string().trim().min(1).max(2000),
      body: z.string().trim().max(12000).optional(),
      ...attributionFields,
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      await assertTaskExists(ctx, args.taskId);
      const now = new Date();
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "tool_call",
        author: "agent",
        body: args.body ?? args.summary,
        toolName: args.toolName,
        toolStatus: "running",
        callSummary: args.summary,
        seat: args.seat ?? null,
        sessionId: args.sessionId ?? null,
        model: args.model ?? null,
        startedAt: now,
        completedAt: null,
        durationMs: null,
        heartbeatAt: now,
      });
      await emitEvent(ctx, args.taskId, "call.started", {
        taskId: args.taskId,
        entryId: id,
        toolName: args.toolName,
        summary: args.summary,
      });
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  completeToolCall: defineAction({
    description:
      "Completes a running tool call in place: sets its result body, final status (ok or error), completed-at timestamp and duration on the same thread entry that startToolCall / logToolCall created.",
    request: z.object({
      taskId: z.number().int().positive(),
      callId: z.number().int().positive(),
      body: z.string().trim().min(1).max(12000),
      toolStatus: z.enum(["ok", "error"]).default("ok"),
      durationMs: z.number().int().nonnegative().max(86400000).optional(),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      const [existing] = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.id, args.callId));
      if (!existing || existing.taskId !== args.taskId || existing.kind !== "tool_call") {
        throw new Error("That tool call no longer exists.");
      }
      // Only a running call can be completed (PR #135 review F-13) —
      // same guard as the logToolCall completion path: the check here
      // plus the conditional update below make completion a one-way,
      // one-time transition.
      if (existing.toolStatus !== "running") {
        throw new Error("That tool call is already completed — a completed call cannot be completed again.");
      }
      const now = new Date();
      const started = existing.startedAt ?? existing.createdAt;
      const [updatedCall] = await db
        .update(schema.threadEntries)
        .set({
          body: args.body,
          toolStatus: args.toolStatus,
          completedAt: now,
          durationMs: args.durationMs ?? Math.max(0, now.getTime() - started.getTime()),
          heartbeatAt: now,
        })
        .where(
          and(
            eq(schema.threadEntries.id, args.callId),
            eq(schema.threadEntries.toolStatus, "running"),
          ),
        )
        .returning();
      if (!updatedCall) {
        throw new Error("That tool call is already completed — a completed call cannot be completed again.");
      }
      // Completion rewrites hash inputs (body / toolStatus): re-seal this
      // entry and everything chained after it.
      await resealFromEntry(ctx, args.taskId, args.callId);
      await emitEvent(ctx, args.taskId, "call.completed", {
        taskId: args.taskId,
        entryId: args.callId,
        toolName: existing.toolName,
        toolStatus: args.toolStatus,
        durationMs: args.durationMs ?? Math.max(0, now.getTime() - started.getTime()),
      });
      await touchTask(ctx, args.taskId);
      invalidateTask(ctx, args.taskId);
      return { id: args.callId };
    },
  }),

  heartbeatToolCall: defineAction({
    description:
      "Refreshes the heartbeat of a running tool call (and its task's last-activity time) so a long-running call reads as alive rather than stalled in the live feed.",
    request: z.object({
      taskId: z.number().int().positive(),
      callId: z.number().int().positive(),
    }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      // The heartbeat may only move a call that is actually this task's
      // running tool call (PR #135 review F-5): a mismatched id must fail
      // loudly, never stamp another task's activity and report success.
      const [entry] = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.id, args.callId));
      if (
        !entry ||
        entry.taskId !== args.taskId ||
        entry.kind !== "tool_call" ||
        entry.toolStatus !== "running"
      ) {
        throw new Error("That tool call is not running for this task.");
      }
      const now = new Date();
      await db
        .update(schema.threadEntries)
        .set({ heartbeatAt: now })
        .where(eq(schema.threadEntries.id, args.callId));
      await touchTask(ctx, args.taskId);
      invalidateTask(ctx, args.taskId);
      return { ok: true };
    },
  }),

  logUpdate: defineAction({
    description:
      "Adds an agent message to a task's thread: a progress report, a receipt, a verdict, or a blocker write-up in the agent's own voice.",
    request: z.object({
      taskId: z.number().int().positive(),
      body: z.string().trim().min(1).max(12000),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      await assertTaskExists(ctx, args.taskId);
      const id = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "update",
        author: "agent",
        body: args.body,
      });
      invalidateTask(ctx, args.taskId);
      return { id };
    },
  }),

  setWaveStatus: defineAction({
    description:
      "Moves one wave to pending, running, done, or blocked, and records the change as a status entry in the thread. Done ticks the wave; the task completes only when every wave is ticked.",
    request: z.object({
      waveId: z.number().int().positive(),
      status: waveStatus,
    }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [before] = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.id, args.waveId));
      if (!before) throw new Error("That wave no longer exists.");
      const statusChanged = before.status !== args.status;
      await db
        .update(schema.waves)
        .set({
          status: args.status,
          updatedAt: new Date(),
          // statusChangedAt is the last-change clock replay reads
          // (F-53/F-55): a no-op call must not advance it when no
          // transition entry is written either (PR #135 follow-up
          // F-106).
          ...(statusChanged ? { statusChangedAt: new Date() } : {}),
        })
        .where(eq(schema.waves.id, args.waveId));
      if (statusChanged) {
        await appendEntry(ctx, {
          taskId: before.taskId,
          kind: "status",
          author: "agent",
          // The wave title is caller free text interpolated into the
          // canonical transition record: sanitise it so a title can
          // never forge a second transition inside this entry
          // (PR #135 follow-up F-110).
          body: `Wave ${before.position} — ${sanitizeStructuredText(before.title)} [#${before.id}]: ${before.status} → ${args.status}`,
        });
        await emitEvent(ctx, before.taskId, "wave.status_changed", {
          taskId: before.taskId,
          waveId: before.id,
          position: before.position,
          fromStatus: before.status,
          toStatus: args.status,
        });
        if (args.status === "blocked") {
          await emitEvent(ctx, before.taskId, "block.entered", {
            taskId: before.taskId,
            source: "wave",
            waveId: before.id,
            fromStatus: before.status,
            toStatus: "blocked",
          });
        } else if (before.status === "blocked") {
          await emitEvent(ctx, before.taskId, "block.cleared", {
            taskId: before.taskId,
            source: "wave",
            waveId: before.id,
            fromStatus: "blocked",
            toStatus: args.status,
          });
        }
      } else {
        await touchTask(ctx, before.taskId);
      }
      invalidateTask(ctx, before.taskId);
      return { ok: true };
    },
  }),

  setTaskStatus: defineAction({
    description:
      "Sets a task's manual status (waiting, running, blocked, or done), or clears it with null to go back to the wave-derived status. The change is recorded as a status entry in the thread, and the status line keeps showing the wave tick counts.",
    request: z.object({
      taskId: z.number().int().positive(),
      status: taskStatus.nullable(),
      note: z.string().trim().max(1000).optional(),
    }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      await db
        .update(schema.tasks)
        .set({ statusOverride: args.status, updatedAt: new Date() })
        .where(eq(schema.tasks.id, args.taskId));
      await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "status",
        author: "agent",
        // The canonical status token always leads the entry (PR #135
        // review F-15): the override parsers and subscription
        // classifiers recognise the generated form, so a caller-supplied
        // note must extend it, never replace it — otherwise the recorded
        // status change is invisible to replay and block alerts. The
        // note is sanitised (PR #135 follow-up F-110) so its free text
        // can never forge a wave transition or a second override token
        // inside this structured entry.
        body: args.status
          ? `Task status set to ${args.status.toUpperCase()}${args.note ? ` — ${sanitizeStructuredText(args.note)}` : ""}`
          : `Task status back to wave-derived${args.note ? ` — ${sanitizeStructuredText(args.note)}` : ""}`,
      });
      if (task.statusOverride !== args.status) {
        await emitEvent(ctx, args.taskId, "task.status_changed", {
          taskId: args.taskId,
          fromStatus: task.statusOverride,
          toStatus: args.status,
        });
        if (args.status === "blocked") {
          await emitEvent(ctx, args.taskId, "block.entered", {
            taskId: args.taskId,
            source: "task",
            waveId: null,
            fromStatus: task.statusOverride,
            toStatus: "blocked",
          });
        } else if (task.statusOverride === "blocked") {
          await emitEvent(ctx, args.taskId, "block.cleared", {
            taskId: args.taskId,
            source: "task",
            waveId: null,
            fromStatus: "blocked",
            toStatus: args.status,
          });
        }
      }
      invalidateTask(ctx, args.taskId);
      return { ok: true };
    },
  }),

  setSlaLimit: defineAction({
    description:
      "Sets a task's per-task staleness SLA limit in minutes, or clears it with null to fall back to the global default of 120 minutes. The change is recorded as a status entry in the thread.",
    request: z.object({
      taskId: z.number().int().positive(),
      slaLimitMinutes: z.number().int().positive().max(10080).nullable(),
    }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      await db
        .update(schema.tasks)
        .set({ slaLimitMinutes: args.slaLimitMinutes, updatedAt: new Date() })
        .where(eq(schema.tasks.id, args.taskId));
      await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "status",
        author: "agent",
        body:
          args.slaLimitMinutes === null
            ? "SLA limit cleared — using the global default of 120 minutes"
            : `SLA limit set to ${args.slaLimitMinutes} minutes`,
      });
      invalidateTask(ctx, args.taskId);
      return { ok: true };
    },
  }),

  addWave: defineAction({
    description: "Adds one more wave to a task's TODO, starting as running.",
    request: z.object({
      taskId: z.number().int().positive(),
      title: z.string().trim().min(1).max(200),
      detail: z.string().trim().max(1000).default(""),
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      await assertTaskExists(ctx, args.taskId);
      const existing = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId));
      const [wave] = await db
        .insert(schema.waves)
        .values({
          taskId: args.taskId,
          position: existing.length + 1,
          title: args.title,
          detail: args.detail,
          status: "running",
        })
        .returning();
      if (!wave) throw new Error("addWave: insert returned no rows");
      await touchTask(ctx, args.taskId);
      invalidateTask(ctx, args.taskId);
      return { id: wave.id };
    },
  }),

  setUpliftedPrompt: defineAction({
    description:
      "Sets or replaces a task's uplifted prompt and appends it to the thread as the uplift entry, right where it belongs in the conversation.",
    request: z.object({
      taskId: z.number().int().positive(),
      upliftedPrompt: z.string().trim().min(1).max(12000),
    }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      await assertTaskExists(ctx, args.taskId);
      await db
        .update(schema.tasks)
        .set({ upliftedPrompt: args.upliftedPrompt, updatedAt: new Date() })
        .where(eq(schema.tasks.id, args.taskId));
      // Via appendEntry so the uplift entry is hash-chained when the
      // task's audit chain is active.
      await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "uplift",
        author: "agent",
        body: args.upliftedPrompt,
      });
      invalidateTask(ctx, args.taskId);
      return { ok: true };
    },
  }),

  listUserReplies: defineAction({
    description:
      "Lists the user's replies across tasks (or within one task), newest first — how the agent picks up what the user said inside the Space since it last looked.",
    request: z.object({
      taskId: z.number().int().positive().optional(),
      limit: z.number().int().positive().max(200).default(50),
    }),
    response: z.object({
      replies: z.array(
        z.object({
          id: z.number(),
          taskId: z.number(),
          taskTitle: z.string(),
          body: z.string(),
          createdAt: z.string(),
        }),
      ),
    }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      // Filter in the query, not in memory (PR #135 review F-6): the
      // reply filter and the limit both apply to replies themselves, so
      // older replies are never crowded out by newer non-reply entries.
      const conditions = [eq(schema.threadEntries.kind, "reply")];
      if (args.taskId !== undefined) {
        conditions.push(eq(schema.threadEntries.taskId, args.taskId));
      }
      const rows = await db
        .select()
        .from(schema.threadEntries)
        .where(and(...conditions))
        .orderBy(desc(schema.threadEntries.id))
        .limit(args.limit);
      const taskRows = await db.select().from(schema.tasks);
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      const replies = rows
        .map((e) => ({
          id: e.id,
          taskId: e.taskId,
          taskTitle: titles.get(e.taskId) ?? "Task",
          body: e.body,
          createdAt: e.createdAt.toISOString(),
        }));
      return { replies };
    },
  }),

  seedProgrammes: defineAction({
    description:
      "Removed for the public repo (Agent Tasks Harness Wave 74 scrub): the original one-time import embedded live programme records — prompts, thread entries and rulings from real programmes — in the source. The console ships without operational data: a fresh deployment starts empty and programmes are commissioned through the Harness. On any database that already has tasks this action was already a no-op; it remains one.",
    request: z.object({}),
    response: z.object({ seeded: z.boolean(), tasks: z.number() }),
    async handler(ctx) {
      const db = ctx.db<typeof schema>();
      const existing = await db.select().from(schema.tasks);
      return { seeded: false, tasks: existing.length };
    },
  }),
  initChain: defineAction({
    description:
      "Starts a task's tamper-evident audit chain, once: appends a chain_genesis entry whose prevHash is a SHA-256 checkpoint digest over all pre-existing thread entries, and chains every later entry onto it. Idempotent — if the chain already exists it is a no-op returning the existing chain head. Pre-chain entries are never modified or backfilled.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({
      started: z.boolean(),
      genesisEntryId: z.number(),
      checkpoint: z.string(),
      headHash: z.string(),
      headEntryId: z.number(),
    }),
    async handler(ctx, args) {
      return await withChainLock(args.taskId, async () => {
        const db = ctx.db<typeof schema>();
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
        if (
          task.chainGenesisEntryId !== null &&
          task.chainHeadHash !== null &&
          task.chainHeadEntryId !== null &&
          task.chainCheckpoint !== null
        ) {
          invalidateTask(ctx, args.taskId);
          return {
            started: false,
            genesisEntryId: task.chainGenesisEntryId,
            checkpoint: task.chainCheckpoint,
            headHash: task.chainHeadHash,
            headEntryId: task.chainHeadEntryId,
          };
        }
        const preEntries = await db
          .select()
          .from(schema.threadEntries)
          .where(eq(schema.threadEntries.taskId, args.taskId))
          .orderBy(asc(schema.threadEntries.id));
        const checkpoint = await computeCheckpoint(preEntries);
        const body =
          `Audit chain started — checkpoint over ${preEntries.length} pre-chain ` +
          `${preEntries.length === 1 ? "entry" : "entries"}: ${checkpoint}`;
        const [genesis] = await db
          .insert(schema.threadEntries)
          .values({
            taskId: args.taskId,
            kind: "chain_genesis",
            author: "system",
            body,
          })
          .returning();
        if (!genesis) throw new Error("initChain: insert returned no rows");
        const entryHash = await computeEntryHash({ ...genesis, prevHash: checkpoint });
        await db.batch([
          db
            .update(schema.threadEntries)
            .set({ prevHash: checkpoint, entryHash })
            .where(eq(schema.threadEntries.id, genesis.id)),
          db
            .update(schema.tasks)
            .set({
              chainHeadHash: entryHash,
              chainHeadEntryId: genesis.id,
              chainGenesisEntryId: genesis.id,
              chainCheckpoint: checkpoint,
              updatedAt: new Date(),
            })
            .where(eq(schema.tasks.id, args.taskId)),
        ]);
        invalidateTask(ctx, args.taskId);
        return {
          started: true,
          genesisEntryId: genesis.id,
          checkpoint,
          headHash: entryHash,
          headEntryId: genesis.id,
        };
      });
    },
  }),

  verifyChain: defineAction({
    description:
      "Recomputes a task's whole audit chain: re-derives the genesis checkpoint from the pre-genesis entries, then walks every chained entry in order checking each prevHash and entryHash, and finally checks the stored chain head on the task row against the actual last chained entry. Returns ok:false with reason 'no-chain' when the task has no chain yet; never creates or repairs anything.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: verifyResult,
    handler: async (ctx, args): Promise<VerifyResult> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      return await computeVerification(task, entryRows);
    },
  }),

  exportReceipt: defineAction({
    description:
      "Exports a JSON audit receipt for a task: id, title, status, generation time, the genesis checkpoint digest and genesis entry id, the full ordered list of chained entries (id, createdAt, kind, prevHash, entryHash), the current head hash, and the result of an internal verifyChain run over the same data.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({
      receipt: z.object({
        taskId: z.number(),
        title: z.string(),
        status: taskStatus,
        statusLine: z.string(),
        generatedAt: z.string(),
        genesis: z
          .object({ entryId: z.number(), checkpoint: z.string() })
          .nullable(),
        chainedEntries: z.array(
          z.object({
            id: z.number(),
            createdAt: z.string(),
            kind: entryKind,
            prevHash: z.string(),
            entryHash: z.string(),
          }),
        ),
        headHash: z.string().nullable(),
        verification: verifyResult,
      }),
    }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId))
        .orderBy(asc(schema.waves.position));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const d = deriveStatus(task, waveRows);
      const verification = await computeVerification(task, entryRows);
      const genesis =
        task.chainGenesisEntryId !== null && task.chainCheckpoint !== null
          ? { entryId: task.chainGenesisEntryId, checkpoint: task.chainCheckpoint }
          : null;
      return {
        receipt: {
          taskId: task.id,
          title: task.title,
          status: d.status,
          statusLine: d.statusLine,
          generatedAt: new Date().toISOString(),
          genesis,
          chainedEntries: entryRows
            .filter(
              (e): e is EntryRow & { prevHash: string; entryHash: string } =>
                e.prevHash !== null && e.entryHash !== null,
            )
            .map((e) => ({
              id: e.id,
              createdAt: e.createdAt.toISOString(),
              kind: e.kind,
              prevHash: e.prevHash,
              entryHash: e.entryHash,
            })),
          headHash: task.chainHeadHash,
          verification,
        },
      };
    },
  }),

  recordTrackerSync: defineAction({
    description:
      "Records the external tracker state (Linear + Notion) for a task: stores the trackerSync object on the task and appends an 'update' thread entry summarising the check only when the verdict is conflict or the Linear/Notion status changed since the previous record; quiet in-sync checks update the field silently. Returns the stored object.",
    request: z.object({
      taskId: z.number().int().positive(),
      trackerSync: trackerSync,
    }),
    response: z.object({ trackerSync: trackerSync }),
    async handler(ctx, args) {
      // Coordinator-recorded, with a thread entry quoting caller
      // fields (PR #135 review F-97): owner-gated with the sibling
      // recorders, and the entry body is flattened below.
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const previous = normalizeTrackerSync(task.trackerSync);
      const next: TrackerSyncInput = args.trackerSync;

      const linearStatusChanged =
        previous !== null &&
        (previous.linear?.status ?? null) !== (next.linear?.status ?? null);
      const linearIssueChanged =
        previous !== null &&
        (previous.linear?.issueId ?? null) !== (next.linear?.issueId ?? null);
      // Notion has no status field; its title (and page identity) is the
      // comparable surface — a retitle or a different page is a change.
      const notionStatusChanged =
        previous !== null &&
        ((previous.notion?.title ?? null) !== (next.notion?.title ?? null) ||
          (previous.notion?.pageId ?? null) !== (next.notion?.pageId ?? null));
      const statusChanged = linearStatusChanged || linearIssueChanged || notionStatusChanged;
      const shouldLog = next.verdict === "conflict" || statusChanged;

      await db
        .update(schema.tasks)
        .set({ trackerSync: next, updatedAt: new Date() })
        .where(eq(schema.tasks.id, args.taskId));

      if (shouldLog) {
        const parts: string[] = [
          `Tracker sync check — verdict: ${next.verdict === "conflict" ? "CONFLICT" : next.verdict}`,
        ];
        if (next.linear) {
          parts.push(
            `Linear: ${next.linear.issueId} (${next.linear.status}${next.linear.statusType ? `, ${next.linear.statusType}` : ""})`,
          );
        } else {
          parts.push("Linear: not linked");
        }
        if (next.notion) {
          parts.push(`Notion: ${next.notion.title} (${next.notion.pageId})`);
        } else {
          parts.push("Notion: not linked");
        }
        if (previous) {
          if (linearStatusChanged) {
            parts.push(
              `Linear status changed: ${previous.linear?.status ?? "—"} → ${next.linear?.status ?? "—"}`,
            );
          }
          if (notionStatusChanged) {
            parts.push(
              `Notion changed: ${previous.notion?.title ?? "—"} → ${next.notion?.title ?? "—"}`,
            );
          }
        }
        parts.push(`Checked at ${next.checkedAt}`);
        if (next.note) parts.push(`Note: ${next.note}`);
        // Via appendEntry so the entry is hash-chained when the task's
        // audit chain is active (Wave 4). The composed summary quotes
        // caller-supplied tracker fields — flattened (F-97) so they
        // cannot forge line structure in the entry.
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "update",
          author: "agent",
          body: flattenNoteText(parts.join(". ")),
        });
      } else {
        await touchTask(ctx, args.taskId);
      }
      invalidateTask(ctx, args.taskId);
      return { trackerSync: next };
    },
  }),

  exportSpaceData: defineAction({
    description:
      "Exports the programme records as one structured JSON payload: every task (including chain-head fields), wave, thread entry, evidence item, saved search filter and tracker-sync record. Decisions, approvals, budgets and other Space tables are not included. Read-only.",
    request: z.object({}),
    response: z.object({ export: exportPayload }),
    handler: async (ctx): Promise<{ export: ExportPayload }> => {
      // The export is the full programme record (PR #135 review
      // F-65): prompts, entry bodies and tracker records leave the
      // Space through it, so it is owner-gated like the other
      // full-record surfaces.
      return { export: await buildExportPayload(ctx) };
    },
  }),

  backupSpaceData: defineAction({
    description:
      "Stores a named snapshot of the programme records (the same payload exportSpaceData returns) in the Space's own snapshots table and returns the backup's summary. When taskId is given, the backup is also recorded as a note entry on that task's thread.",
    request: z.object({
      name: z.string().trim().min(1).max(160),
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ backup: backupSummary }),
    handler: async (ctx, args): Promise<{ backup: BackupSummary }> => {
      const db = ctx.db<typeof schema>();
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const payload = await buildExportPayload(ctx);
      const [row] = await db
        .insert(schema.snapshots)
        .values({ name: args.name, payload: JSON.stringify(payload) })
        .returning();
      if (!row) throw new Error("backupSpaceData: insert returned no rows");
      if (args.taskId !== undefined) {
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            `Backup created: “${args.name}” (snapshot #${row.id}) — ` +
            `${payload.tasks.length} tasks, ${payload.waves.length} waves, ` +
            `${payload.entries.length} entries, ${payload.searchFilters.length} saved filters.`,
        });
        invalidateTask(ctx, args.taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["backups"]] });
      return { backup: summarizeBackup(row) };
    },
  }),

  listBackups: defineAction({
    description:
      "Lists every stored Space backup snapshot, newest first, with the counts of tasks, waves, entries and saved filters each snapshot holds. The payloads themselves are not returned.",
    request: z.object({}),
    response: z.object({ backups: z.array(backupSummary) }),
    handler: async (ctx): Promise<{ backups: BackupSummary[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.snapshots)
        .orderBy(desc(schema.snapshots.id));
      return { backups: rows.map(summarizeBackup) };
    },
  }),

  restoreBackup: defineAction({
    description:
      "Restores a stored backup snapshot additively: tasks whose ids do not exist yet are re-inserted with their waves and entries; a task whose id already exists is skipped whole and reported in skippedTaskIds. Nothing is ever deleted or overwritten — tasks created after the backup stay untouched. Saved filters are restored the same way (skipped on id collision). When taskId is given, the restore and its skips are recorded as a note entry on that task's thread.",
    request: z.object({
      backupId: z.number().int().positive(),
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ report: restoreReport }),
    handler: async (ctx, args): Promise<{ report: RestoreReport }> => {
      const db = ctx.db<typeof schema>();
      const [snapshot] = await db
        .select()
        .from(schema.snapshots)
        .where(eq(schema.snapshots.id, args.backupId));
      if (!snapshot) throw new Error("That backup no longer exists.");
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      let payload: ExportPayload;
      try {
        const parsed = exportPayload.safeParse(normalizeExportJson(JSON.parse(snapshot.payload)));
        if (!parsed.success) throw new Error("unparseable");
        payload = parsed.data;
      } catch {
        throw new Error("That backup's stored data could not be read, so nothing was restored.");
      }

      const existingTasks = await db.select().from(schema.tasks);
      const existingTaskIds = new Set(existingTasks.map((t) => t.id));
      // Deletion is final (PR #135 review F-61): a tombstoned task id
      // is never resurrected, whatever the payload holds — the
      // tombstone, not the scrub timing, carries the F-21 guarantee.
      const tombstonedTaskIds = new Set(
        (await db.select().from(schema.deletedTasks)).map((r) => r.taskId),
      );
      const existingEvidenceIds = new Set(
        (await db.select().from(schema.evidence)).map((ev) => ev.id),
      );
      const existingWaveIds = new Set(
        (await db.select().from(schema.waves)).map((w) => w.id),
      );
      const existingEntryIds = new Set(
        (await db.select().from(schema.threadEntries)).map((e) => e.id),
      );
      const existingFilterIds = new Set(
        (await db.select().from(schema.searchFilters)).map((f) => f.id),
      );

      // Every insert lands in one batch: a failure leaves nothing behind,
      // so a rerun is never skipped over half-restored (empty) tasks.
      const statements: BatchItem<"sqlite">[] = [];
      const restoredTaskIds: number[] = [];
      const skippedTaskIds: number[] = [];
      for (const t of payload.tasks) {
        if (existingTaskIds.has(t.id) || tombstonedTaskIds.has(t.id)) {
          skippedTaskIds.push(t.id);
          continue;
        }
        statements.push(db.insert(schema.tasks).values({
          id: t.id,
          title: t.title,
          prompt: t.prompt,
          upliftedPrompt: t.upliftedPrompt,
          statusOverride: t.statusOverride,
          slaLimitMinutes: t.slaLimitMinutes,
          chainHeadHash: t.chainHeadHash,
          chainHeadEntryId: t.chainHeadEntryId,
          chainGenesisEntryId: t.chainGenesisEntryId,
          chainCheckpoint: t.chainCheckpoint,
          trackerSync: t.trackerSync,
          createdAt: new Date(t.createdAt),
          updatedAt: new Date(t.updatedAt),
        }));
        existingTaskIds.add(t.id);
        restoredTaskIds.push(t.id);
      }
      const restoredSet = new Set(restoredTaskIds);

      let restoredWaves = 0;
      for (const w of payload.waves) {
        if (!restoredSet.has(w.taskId)) continue;
        const base = {
          taskId: w.taskId,
          position: w.position,
          title: w.title,
          detail: w.detail,
          status: w.status,
          createdAt: new Date(w.createdAt),
          updatedAt: new Date(w.updatedAt),
          statusChangedAt: w.statusChangedAt ? new Date(w.statusChangedAt) : new Date(w.updatedAt),
        };
        // Keep the original wave id when it is free; on a collision the
        // wave is still restored, under a fresh id (wave ids are not
        // referenced by hashes or other rows).
        statements.push(
          existingWaveIds.has(w.id)
            ? db.insert(schema.waves).values(base)
            : db.insert(schema.waves).values({ id: w.id, ...base }),
        );
        existingWaveIds.add(w.id);
        restoredWaves += 1;
      }
      let restoredEntries = 0;
      let skippedEntries = 0;
      const restoredEntryIds = new Set<number>();
      for (const e of payload.entries) {
        if (!restoredSet.has(e.taskId)) continue;
        // Entry ids ARE hash inputs, so a colliding entry cannot be
        // re-inserted under a new id without breaking its chain — skip it
        // and report the skip instead.
        if (existingEntryIds.has(e.id)) {
          skippedEntries += 1;
          continue;
        }
        statements.push(
          db.insert(schema.threadEntries).values({
            id: e.id,
            taskId: e.taskId,
            kind: e.kind,
            author: e.author,
            body: e.body,
            toolName: e.toolName,
            toolStatus: e.toolStatus,
            callSummary: e.callSummary,
            seat: e.seat,
            sessionId: e.sessionId,
            model: e.model,
            startedAt: e.startedAt ? new Date(e.startedAt) : null,
            completedAt: e.completedAt ? new Date(e.completedAt) : null,
            durationMs: e.durationMs,
            heartbeatAt: e.heartbeatAt ? new Date(e.heartbeatAt) : null,
            prevHash: e.prevHash,
            entryHash: e.entryHash,
            createdAt: new Date(e.createdAt),
          }),
        );
        existingEntryIds.add(e.id);
        restoredEntryIds.add(e.id);
        restoredEntries += 1;
      }
      let restoredFilters = 0;
      let skippedFilters = 0;
      for (const f of payload.searchFilters) {
        if (existingFilterIds.has(f.id)) {
          skippedFilters += 1;
          continue;
        }
        statements.push(
          db.insert(schema.searchFilters).values({
            id: f.id,
            name: f.name,
            query: f.query,
            taskId: f.taskId,
            kind: f.kind,
            toolStatus: f.toolStatus,
            createdAt: new Date(f.createdAt),
          }),
        );
        existingFilterIds.add(f.id);
        restoredFilters += 1;
      }
      let restoredEvidence = 0;
      let skippedEvidence = 0;
      for (const ev of payload.evidence) {
        if (!restoredSet.has(ev.taskId)) continue;
        // Evidence rides only with its host entry (PR #135 review
        // F-81): an entry skipped on id collision (or absent from the
        // payload) must not gain this snapshot's evidence — it would
        // point at a pre-existing or dangling entry.
        if (!restoredEntryIds.has(ev.entryId)) {
          skippedEvidence += 1;
          continue;
        }
        if (existingEvidenceIds.has(ev.id)) {
          skippedEvidence += 1;
          continue;
        }
        statements.push(
          db.insert(schema.evidence).values({
            id: ev.id,
            entryId: ev.entryId,
            taskId: ev.taskId,
            kind: ev.kind,
            label: ev.label,
            url: ev.url,
            textValue: ev.textValue,
            createdAt: new Date(ev.createdAt),
          }),
        );
        existingEvidenceIds.add(ev.id);
        restoredEvidence += 1;
      }
      const [first, ...rest] = statements;
      if (first) await db.batch([first, ...rest]);

      // Restore-time chain verification (PR #135 review F-60): a
      // restored task whose chain does not recompute is named in the
      // report now, not discovered later as an unexplained mismatch.
      const warnings: string[] = [];
      for (const taskId of restoredTaskIds) {
        const [restoredTask] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, taskId));
        if (!restoredTask || restoredTask.chainGenesisEntryId === null) continue;
        const restoredEntries = await db
          .select()
          .from(schema.threadEntries)
          .where(eq(schema.threadEntries.taskId, taskId))
          .orderBy(asc(schema.threadEntries.id));
        const verification = await computeVerification(restoredTask, restoredEntries);
        if (!verification.ok) {
          warnings.push(
            `Task #${taskId} ("${restoredTask.title}") was restored but its audit chain does not verify (${verification.reason ?? "unknown"}) — treat its restored history as unverified.`,
          );
        }
      }

      const report: RestoreReport = {
        backupId: snapshot.id,
        backupName: snapshot.name,
        restoredTaskIds,
        skippedTaskIds,
        restoredWaves,
        restoredEntries,
        skippedEntries,
        restoredFilters,
        skippedFilters,
        restoredEvidence,
        skippedEvidence,
        warnings,
      };

      if (args.taskId !== undefined) {
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            `Backup restored: “${snapshot.name}” (snapshot #${snapshot.id}) — ` +
            `${restoredTaskIds.length} task${restoredTaskIds.length === 1 ? "" : "s"} restored` +
            (skippedTaskIds.length > 0
              ? `, ${skippedTaskIds.length} skipped because their ids already exist (${skippedTaskIds.join(", ")})`
              : "") +
            `; ${restoredWaves} waves, ${restoredEntries} entries, ${restoredFilters} saved filters restored. ` +
            `Restore is additive — nothing was deleted.`,
        });
      }
      ctx.invalidateQueries({
        queryKeys: [["tasks"], ["backups"], ["search-filters"]],
      });
      for (const id of restoredTaskIds) invalidateTask(ctx, id);
      if (args.taskId !== undefined) invalidateTask(ctx, args.taskId);
      return { report };
    },
  }),

  getAlertRouting: defineAction({
    description:
      "Returns the fixed alert routing configuration for this Space: quiet hours 21:30–06:30 AEDT and the severity → destination rules (high: block-entered, chain-mismatch, tracker-conflict, store-down → Space thread + main chat, never deferred; medium: stalled, feed-dark over 2h, error-rate over 25% → Space thread + main chat, deferred in quiet hours; low: wave landed, programme completed, block cleared → Space thread only, deferred in quiet hours), plus the honest share-link status. Read-only.",
    request: z.object({}),
    response: z.object({ routing: alertRouting }),
    handler: async (): Promise<{ routing: AlertRouting }> => {
      return {
        routing: {
          quietHours: {
            start: "21:30",
            end: "06:30",
            timezone: "Australia/Sydney (AEDT)",
            label: "Quiet hours 21:30–06:30 AEDT",
          },
          rules: [
            {
              severity: "high",
              events: ["block-entered", "chain-mismatch", "tracker-conflict", "store-down"],
              destinations: ["Space thread", "Main chat"],
              deferredDuringQuietHours: false,
            },
            {
              severity: "medium",
              events: ["stalled", "feed-dark over 2h", "error-rate over 25%"],
              destinations: ["Space thread", "Main chat"],
              deferredDuringQuietHours: true,
            },
            {
              severity: "low",
              events: ["wave landed", "programme completed", "block cleared"],
              destinations: ["Space thread"],
              deferredDuringQuietHours: true,
            },
          ],
          shareLinks: {
            available: false,
            note: "Read-only public share links are not available for this Space: the platform returned “Sharing server-backed artifacts is not enabled” when sharing was attempted on 2026-12-17. The closest equivalent is this in-Space export and backup facility.",
          },
        },
      };
    },
  }),

  getSeatStats: defineAction({
    description:
      "Returns multi-agent attribution stats computed at read time from tool-call entries (nothing stored): per seat — and per model where a model was recorded — call counts, ok/error counts and error rate, total and average duration, and tasks touched. Calls logged without seat/sessionId/model fall into an explicit 'unattributed' seat bucket, and the response reports what fraction of all calls carry attribution (coverage). Attribution is never backfilled or guessed.",
    request: z.object({}),
    response: seatStatsResponse,
    handler: async (ctx): Promise<SeatStatsResponse> => {
      const db = ctx.db<typeof schema>();
      const entryRows = await db.select().from(schema.threadEntries);
      return computeSeatStats(entryRows, new Date());
    },
  }),

  getSloStatus: defineAction({
    description:
      "Returns SLO status computed at read time from the record (nothing stored): programmes are classed by wave count — large (8+ waves), standard (4–7), small (3 or fewer) — and for each class the action returns task count, completed count, tasks that ever blocked, the completion-without-block rate against its target (large 70%, standard 80%, small 90%), the median block duration in minutes against its target (large 240, standard 120, small 60), and an error-budget line (remaining budget and 'within budget' / 'budget exhausted'). Targets are initial targets set by Wave 19 and are labelled as adjustable targets, not facts.",
    request: z.object({}),
    response: sloStatusResponse,
    handler: async (ctx): Promise<SloStatusResponse> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks);
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db.select().from(schema.threadEntries);
      return computeSloStatus(taskRows, waveRows, entryRows, new Date());
    },
  }),

  getConditionalAlerts: defineAction({
    description:
      "Evaluates the conditional alert rule 'notify only if a block persists beyond N minutes' (thresholdMinutes, default 60) against currently-blocked tasks, computed at read time: returns blocked tasks split into 'alerting' (block age at or beyond the threshold, with age) and 'pending' (block younger than the threshold, with minutes remaining before it would alert), so the reconcile path can implement persistence-gated notification. Read-only; nothing is stored and no notification is sent by this action.",
    request: z.object({
      thresholdMinutes: z.number().int().positive().max(10080).optional(),
    }),
    response: conditionalAlertsResponse,
    handler: async (ctx, args): Promise<ConditionalAlertsResponse> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks);
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db.select().from(schema.threadEntries);
      return computeConditionalAlerts(
        taskRows,
        waveRows,
        entryRows,
        args.thresholdMinutes ?? 60,
        new Date(),
      );
    },
  }),

  dispatchLaneAction: defineAction({
    description:
      "Records an owner instruction (pause, resume, nudge, or rebrief) for a task's owning lane as a lane_action thread entry. The entry states honestly that the instruction is queued for the lane to pick up via the reconcile/sentinel path — the Space cannot message other chats directly. Pause also sets the task's manual status to waiting; resume clears a manual waiting status back to running unless the task is blocked, in which case the resume is recorded as queued pending the block clearing. Returns the created entry id.",
    request: z.object({
      taskId: z.number().int().positive(),
      actionType: laneActionType,
      note: z.string().trim().max(1000).optional(),
    }),
    response: z.object({ entryId: z.number(), effect: z.string() }),
    handler: async (
      ctx,
      args,
    ): Promise<{ entryId: number; effect: string }> => {
      // A lane dispatch is an owner instruction (PR #135 review
      // F-48): it is written as a user-authored entry and picked up
      // by the owning lane as one, so dispatching requires an owner
      // principal, exactly like postReply.
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId));
      const derived = deriveStatus(task, waveRows);
      const note = args.note?.trim() ?? "";
      const queued =
        "Queued for the owning lane to pick up via the reconcile/sentinel path — this Space cannot message other chats directly, so nothing has been delivered to the lane yet; the instruction takes effect when the lane next reconciles.";
      const label = args.actionType.toUpperCase();
      let body: string;
      let effect: string;

      if (args.actionType === "pause") {
        body = `Lane action dispatched: PAUSE.${note ? ` Note: ${note}.` : ""} ${queued} This task's manual status has been set to WAITING in this Space.`;
        const entryId = await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "lane_action",
          author: "user",
          body,
        });
        await db
          .update(schema.tasks)
          .set({ statusOverride: "waiting", updatedAt: new Date() })
          .where(eq(schema.tasks.id, args.taskId));
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "status",
          author: "user",
          body: `Task status set to WAITING — paused from the Space (lane action entry #${entryId})`,
        });
        effect = "paused — manual status set to waiting in this Space, dispatch queued for the lane";
        await emitEvent(ctx, args.taskId, "lane_action.dispatched", {
          taskId: args.taskId,
          entryId,
          actionType: args.actionType,
          effect,
        });
        invalidateTask(ctx, args.taskId);
        return { entryId, effect };
      }

      if (args.actionType === "resume") {
        if (derived.status === "blocked") {
          body = `Lane action dispatched: RESUME.${note ? ` Note: ${note}.` : ""} This task is currently BLOCKED, so the resume is queued pending the block clearing — the manual status has not been changed. ${queued}`;
          effect = "resume queued — task is blocked, manual status unchanged";
        } else if (task.statusOverride === "waiting") {
          body = `Lane action dispatched: RESUME.${note ? ` Note: ${note}.` : ""} ${queued} The manual WAITING status has been cleared in this Space, so the task reads from its waves again.`;
          effect = "resumed — manual waiting status cleared in this Space, dispatch queued for the lane";
        } else {
          body = `Lane action dispatched: RESUME.${note ? ` Note: ${note}.` : ""} ${queued} No manual WAITING status was set in this Space, so there was nothing to clear here.`;
          effect = "recorded — no manual waiting status to clear, dispatch queued for the lane";
        }
        const entryId = await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "lane_action",
          author: "user",
          body,
        });
        if (derived.status !== "blocked" && task.statusOverride === "waiting") {
          await db
            .update(schema.tasks)
            .set({ statusOverride: null, updatedAt: new Date() })
            .where(eq(schema.tasks.id, args.taskId));
          await appendEntry(ctx, {
            taskId: args.taskId,
            kind: "status",
            author: "user",
            body: `Task status back to wave-derived — resumed from the Space (lane action entry #${entryId})`,
          });
        }
        await emitEvent(ctx, args.taskId, "lane_action.dispatched", {
          taskId: args.taskId,
          entryId,
          actionType: args.actionType,
          effect,
        });
        invalidateTask(ctx, args.taskId);
        return { entryId, effect };
      }

      // nudge / rebrief record only.
      body = `Lane action dispatched: ${label}.${note ? ` Note: ${note}.` : ""} ${queued}`;
      const entryId = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "lane_action",
        author: "user",
        body,
      });
      effect =
        args.actionType === "nudge"
          ? "nudge recorded and queued for the lane"
          : "rebrief recorded and queued for the lane";
      await emitEvent(ctx, args.taskId, "lane_action.dispatched", {
        taskId: args.taskId,
        entryId,
        actionType: args.actionType,
        effect,
      });
      invalidateTask(ctx, args.taskId);
      return { entryId, effect };
    },
  }),

  raiseApproval: defineAction({
    description:
      "Queues a pending owner decision in the approval inbox against a task: a question, the options to choose between (each with the consequence of choosing it), an optional recommended option index, and context. Returns the new approval id.",
    request: z.object({
      taskId: z.number().int().positive(),
      question: z.string().trim().min(1).max(500),
      options: z
        .array(
          z.object({
            label: z.string().trim().min(1).max(200),
            consequence: z.string().trim().max(1000),
          }),
        )
        .min(1)
        .max(8),
      recommendedOption: z.number().int().min(0).optional(),
      context: z.string().trim().max(4000).default(""),
    }),
    response: z.object({ approvalId: z.number() }),
    handler: async (ctx, args): Promise<{ approvalId: number }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      if (
        args.recommendedOption !== undefined &&
        args.recommendedOption >= args.options.length
      ) {
        throw new Error("The recommended option index is outside the options provided.");
      }
      const [row] = await db
        .insert(schema.approvals)
        .values({
          taskId: args.taskId,
          question: args.question,
          options: args.options,
          recommendedOption: args.recommendedOption ?? null,
          context: args.context,
          status: "pending",
        })
        .returning();
      if (!row) throw new Error("raiseApproval: insert returned no rows");
      await emitEvent(ctx, args.taskId, "approval.raised", {
        taskId: args.taskId,
        approvalId: row.id,
        question: args.question,
      });
      await touchTask(ctx, args.taskId);
      invalidateTask(ctx, args.taskId);
      return { approvalId: row.id };
    },
  }),

  listApprovals: defineAction({
    description:
      "Lists the approval inbox, newest first: every stored approval (pending and resolved) plus derived read-only pending items for blocked tasks whose latest status entry reads as awaiting an owner decision. Derived items are labelled source 'derived', have a null id, and cannot be resolved through resolveApproval.",
    request: z.object({}),
    response: z.object({
      approvals: z.array(approvalOut),
      pendingCount: z.number(),
    }),
    handler: async (
      ctx,
    ): Promise<{ approvals: ApprovalOut[]; pendingCount: number }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks);
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      const storedRows = await db
        .select()
        .from(schema.approvals)
        .orderBy(desc(schema.approvals.id));
      const stored = storedRows.map((r) =>
        toApprovalOut(r, titles.get(r.taskId) ?? "Task"),
      );
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db.select().from(schema.threadEntries);
      const derived = deriveApprovals(taskRows, waveRows, entryRows);
      const approvals = [...stored, ...derived].sort((a, b) =>
        b.createdAt.localeCompare(a.createdAt),
      );
      return {
        approvals,
        pendingCount: approvals.filter((a) => a.status === "pending").length,
      };
    },
  }),

  resolveApproval: defineAction({
    description:
      "Records the owner's ruling on a stored pending approval: the chosen option (by index or by label), plus an optional note. The ruling is appended to the owning task's thread verbatim — question, chosen option, note — and the resolution is returned. Derived inbox items have no stored id and cannot be resolved here.",
    request: z.object({
      approvalId: z.number().int().positive(),
      chosenOptionIndex: z.number().int().min(0).optional(),
      chosenOptionLabel: z.string().trim().min(1).max(200).optional(),
      note: z.string().trim().max(1000).optional(),
    }),
    response: z.object({
      approvalId: z.number(),
      taskId: z.number(),
      question: z.string(),
      chosenOption: z.string(),
      chosenOptionIndex: z.number().nullable(),
      note: z.string().nullable(),
      entryId: z.number(),
      resolvedAt: z.string(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{
      approvalId: number;
      taskId: number;
      question: string;
      chosenOption: string;
      chosenOptionIndex: number | null;
      note: string | null;
      entryId: number;
      resolvedAt: string;
    }> => {
      const db = ctx.db<typeof schema>();
      // A ruling is the owner's act (PR #135 review F-35): only an
      // owner principal may resolve, and the decision log records how
      // the owner acted (own session vs Muse delegation) instead of
      // an unconditional owner attribution.
      const principal = requireOwnerPrincipal(ctx, "resolveApproval");
      const [approval] = await db
        .select()
        .from(schema.approvals)
        .where(eq(schema.approvals.id, args.approvalId));
      if (!approval) {
        throw new Error(
          "That approval no longer exists. Derived inbox items have no stored approval — raise one for the task first, or let the owning lane clear the block through its normal path.",
        );
      }
      if (approval.status === "resolved") {
        throw new Error("That approval has already been resolved.");
      }
      const options: ApprovalOptionOut[] = Array.isArray(approval.options)
        ? approval.options
        : [];
      let chosenOption: string;
      let chosenOptionIndex: number | null = null;
      if (args.chosenOptionIndex !== undefined) {
        const picked = options[args.chosenOptionIndex];
        if (!picked) {
          throw new Error("The chosen option index is outside the options on this approval.");
        }
        chosenOption = picked.label;
        chosenOptionIndex = args.chosenOptionIndex;
      } else if (args.chosenOptionLabel !== undefined) {
        const idx = options.findIndex((o) => o.label === args.chosenOptionLabel);
        if (idx < 0) {
          throw new Error("The chosen option label matches none of the options on this approval.");
        }
        chosenOption = args.chosenOptionLabel;
        chosenOptionIndex = idx;
      } else {
        throw new Error("Choose an option to record the ruling.");
      }
      const note = args.note?.trim() ? args.note.trim() : null;
      const resolvedAt = new Date();
      // Claim the approval atomically BEFORE writing anything (PR #135
      // review F-16): the conditional update lands only while the row
      // is still pending, so two concurrent resolves cannot both pass
      // the check and double-write ruling entries and decisions. The
      // thread entry is appended after the claim and its id recorded on
      // the already-claimed row.
      const [claimed] = await db
        .update(schema.approvals)
        .set({
          status: "resolved",
          chosenOption,
          chosenOptionIndex,
          resolutionNote: note,
          resolvedAt,
        })
        .where(
          and(
            eq(schema.approvals.id, approval.id),
            eq(schema.approvals.status, "pending"),
          ),
        )
        .returning();
      if (!claimed) {
        throw new Error("That approval has already been resolved.");
      }
      const entryId = await appendEntry(ctx, {
        taskId: approval.taskId,
        kind: "status",
        author: "user",
        body: `Approval #${approval.id} resolved — Question: ${approval.question} · Ruling: ${chosenOption}${note ? ` · Note: ${note}` : ""}`,
      });
      await db
        .update(schema.approvals)
        .set({ resolutionEntryId: entryId })
        .where(eq(schema.approvals.id, approval.id));
      // Wave 15: the ruling also lands in the immutable decision log —
      // ruling = the chosen option, context = the approval question —
      // so owner rulings are in the log without double entry.
      const [decisionRow] = await db
        .insert(schema.decisions)
        .values({
          taskId: approval.taskId,
          ruling: chosenOption,
          context: approval.question,
          decidedBy: principal.label,
          sourceEntryId: entryId,
        })
        .returning();
      await emitEvent(ctx, approval.taskId, "approval.resolved", {
        taskId: approval.taskId,
        approvalId: approval.id,
        chosenOption,
        entryId,
      });
      await emitEvent(ctx, approval.taskId, "ruling.recorded", {
        taskId: approval.taskId,
        approvalId: approval.id,
        decisionId: decisionRow?.id ?? null,
        chosenOption,
        entryId,
      });
      ctx.invalidateQueries({ queryKeys: [["decisions"]] });
      invalidateTask(ctx, approval.taskId);
      return {
        approvalId: approval.id,
        taskId: approval.taskId,
        question: approval.question,
        chosenOption,
        chosenOptionIndex,
        note,
        entryId,
        resolvedAt: resolvedAt.toISOString(),
      };
    },
  }),

  simulateScenario: defineAction({
    description:
      "Read-only what-if simulation for one task (nothing is stored, no entries are created): given pauseDays (pause this programme for N days) and/or slipDays (its current wave slips by N days), it computes the task's wave velocity and ETA before and after the scenario using the same computation as getFleetHealth, and the downstream effect on dependent tasks using only the evidenced edges from getDependencyGraph — each dependent's ETA shifts by the same total delay. Where no evidenced edges exist, downstream is empty and downstreamNote says so plainly. Every ETA is labelled an estimate and carries its basis (the velocity window).",
    request: z.object({
      taskId: z.number().int().positive(),
      pauseDays: z.number().int().min(0).max(365).default(0),
      slipDays: z.number().int().min(0).max(365).default(0),
    }),
    response: simulationResponse,
    handler: async (ctx, args): Promise<z.infer<typeof simulationResponse>> => {
      const totalDelayDays = args.pauseDays + args.slipDays;
      if (totalDelayDays <= 0) {
        throw new Error("Set a pause or a slip of at least one day to simulate.");
      }
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const allWaves = await db.select().from(schema.waves);
      const allEntries = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const now = new Date();
      const wavesOf = (id: number) => allWaves.filter((w) => w.taskId === id);
      const entriesOf = (id: number) => allEntries.filter((e) => e.taskId === id);

      const health = computeFleetHealthRow(task, wavesOf(task.id), entriesOf(task.id), now);
      const basis = velocityBasis(task, health.wavesDone, health.waveVelocityPerDay, now);
      const etaBefore: number | null = health.status === "done" ? 0 : health.etaDays;
      const etaAfter: number | null =
        etaBefore === null
          ? null
          : health.status === "done"
            ? 0
            : Math.round((etaBefore + totalDelayDays) * 100) / 100;
      const etaDate = (eta: number | null): string | null =>
        eta === null ? null : new Date(now.getTime() + eta * 86400000).toISOString();

      // Downstream: transitive dependents over evidenced edges only.
      const graph = computeDependencyGraph(taskRows, allWaves, allEntries, now);
      const dependentsOf = new Map<number, number[]>();
      for (const e of graph.edges) {
        const arr = dependentsOf.get(e.toTaskId) ?? [];
        if (!arr.includes(e.fromTaskId)) arr.push(e.fromTaskId);
        dependentsOf.set(e.toTaskId, arr);
      }
      const closure = new Set<number>();
      const queue: number[] = [...(dependentsOf.get(task.id) ?? [])];
      while (queue.length > 0) {
        const cur = queue.shift();
        if (cur === undefined || closure.has(cur) || cur === task.id) continue;
        closure.add(cur);
        for (const nxt of dependentsOf.get(cur) ?? []) {
          if (!closure.has(nxt)) queue.push(nxt);
        }
      }
      const taskById = new Map(taskRows.map((t) => [t.id, t]));
      const downstream: SimulationDependent[] = [...closure]
        .map((depId): SimulationDependent | null => {
          const depTask = taskById.get(depId);
          if (!depTask) return null;
          const depHealth = computeFleetHealthRow(
            depTask,
            wavesOf(depId),
            entriesOf(depId),
            now,
          );
          const depBasis = velocityBasis(
            depTask,
            depHealth.wavesDone,
            depHealth.waveVelocityPerDay,
            now,
          );
          const depBefore: number | null =
            depHealth.status === "done" ? 0 : depHealth.etaDays;
          const depAfter: number | null =
            depBefore === null
              ? null
              : depHealth.status === "done"
                ? 0
                : Math.round((depBefore + totalDelayDays) * 100) / 100;
          const evidenceEntryIds = graph.edges
            .filter(
              (e) =>
                e.fromTaskId === depId &&
                (e.toTaskId === task.id || closure.has(e.toTaskId)),
            )
            .map((e) => e.evidenceEntryId)
            .filter((v): v is number => typeof v === "number");
          return {
            taskId: depId,
            title: depTask.title,
            status: depHealth.status,
            wavesDone: depHealth.wavesDone,
            wavesTotal: depHealth.wavesTotal,
            velocityPerDay: depHealth.waveVelocityPerDay,
            velocityBasis: depBasis.basis,
            etaDaysBefore: depBefore,
            etaDaysAfter: depAfter,
            etaDateBefore: etaDate(depBefore),
            etaDateAfter: etaDate(depAfter),
            delayDays: depHealth.status === "done" ? 0 : totalDelayDays,
            evidenceEntryIds: [...new Set(evidenceEntryIds)],
          };
        })
        .filter((d): d is SimulationDependent => d !== null)
        .sort((a, b) => a.title.localeCompare(b.title));

      const hasEvidencedEdges = downstream.length > 0;
      return {
        simulation: {
          taskId: task.id,
          title: task.title,
          status: health.status,
          wavesDone: health.wavesDone,
          wavesTotal: health.wavesTotal,
          wavesRemaining: Math.max(0, health.wavesTotal - health.wavesDone),
          velocityPerDay: health.waveVelocityPerDay,
          velocityWindowDays: basis.windowDays,
          velocityBasis: basis.basis,
          etaDaysBefore: etaBefore,
          etaDaysAfter: etaAfter,
          etaDateBefore: etaDate(etaBefore),
          etaDateAfter: etaDate(etaAfter),
          pauseDays: args.pauseDays,
          slipDays: args.slipDays,
          totalDelayDays,
          hasEvidencedEdges,
          downstreamNote: hasEvidencedEdges
            ? `${downstream.length} dependent programme${downstream.length === 1 ? "" : "s"} follow${downstream.length === 1 ? "s" : ""} from evidenced dependency edges; each unfinished dependent's estimated ETA shifts by the same ${totalDelayDays}-day delay. All figures are estimates on the velocity basis shown.`
            : `No evidenced dependency edges point at this programme, so no downstream effect can be shown — only this task's own estimated shift of ${totalDelayDays} day${totalDelayDays === 1 ? "" : "s"} is reported. An unevidenced dependency is never invented.`,
          downstream,
          generatedAt: now.toISOString(),
          isEstimate: true,
        },
      };
    },
  }),

  setBudget: defineAction({
    description:
      "Sets (or updates) the one budget for a task: maxCalls and/or maxErrorRate (a fraction 0–1) and/or maxDurationMinutes — at least one limit must end up set. A field left out keeps its existing value on update; pass null to clear a limit. Returns the budget with its current usage and circuit-breaker state, computed exactly as getBudgets computes it.",
    request: z.object({
      taskId: z.number().int().positive(),
      maxCalls: z.number().int().positive().max(1000000).nullable().optional(),
      maxErrorRate: z.number().min(0).max(1).nullable().optional(),
      maxDurationMinutes: z.number().int().positive().max(525600).nullable().optional(),
    }),
    response: setBudgetResponse,
    handler: async (ctx, args): Promise<z.infer<typeof setBudgetResponse>> => {
      if (
        args.maxCalls === undefined &&
        args.maxErrorRate === undefined &&
        args.maxDurationMinutes === undefined
      ) {
        throw new Error("Set at least one budget limit: calls, error rate, or duration.");
      }
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const [existing] = await db
        .select()
        .from(schema.budgets)
        .where(eq(schema.budgets.taskId, args.taskId));
      const merged = {
        maxCalls: args.maxCalls !== undefined ? args.maxCalls : (existing?.maxCalls ?? null),
        maxErrorRate:
          args.maxErrorRate !== undefined ? args.maxErrorRate : (existing?.maxErrorRate ?? null),
        maxDurationMinutes:
          args.maxDurationMinutes !== undefined
            ? args.maxDurationMinutes
            : (existing?.maxDurationMinutes ?? null),
      };
      if (
        merged.maxCalls === null &&
        merged.maxErrorRate === null &&
        merged.maxDurationMinutes === null
      ) {
        throw new Error("At least one budget limit must be set: calls, error rate, or duration.");
      }
      let row: BudgetRow;
      if (existing) {
        const [updated] = await db
          .update(schema.budgets)
          .set({ ...merged, updatedAt: new Date() })
          .where(eq(schema.budgets.id, existing.id))
          .returning();
        if (!updated) throw new Error("setBudget: update returned no rows");
        row = updated;
      } else {
        // Upsert on the unique task_id (PR #135 review F-89): two
        // concurrent first-time calls can both read "no budget"; the
        // loser's insert becomes an update of the winner's row
        // instead of a raw constraint failure.
        const [inserted] = await db
          .insert(schema.budgets)
          .values({ taskId: args.taskId, ...merged })
          .onConflictDoUpdate({
            target: schema.budgets.taskId,
            set: { ...merged, updatedAt: new Date() },
          })
          .returning();
        if (!inserted) throw new Error("setBudget: insert returned no rows");
        row = inserted;
      }
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId));
      ctx.invalidateQueries({ queryKeys: [["budgets"], ["task", args.taskId], ["tasks"]] });
      return { budget: computeBudgetOut(row, task, entryRows) };
    },
  }),

  getBudgets: defineAction({
    description:
      "Returns every task budget with its current usage computed at read time from the entry log (tool-call count, error rate over completed calls, elapsed minutes since the budget was set) and its circuit-breaker state: 'tripped' with the breached metric and the numbers when usage exceeds a set threshold, otherwise 'within'. The breaker applies no automatic status change — acknowledging a trip via acknowledgeBudgetTrip only records a dispatch entry on the task thread.",
    request: z.object({}),
    response: budgetsResponse,
    handler: async (ctx): Promise<BudgetsResponse> => {
      const db = ctx.db<typeof schema>();
      const budgetRows = await db
        .select()
        .from(schema.budgets)
        .orderBy(asc(schema.budgets.id));
      const taskRows = await db.select().from(schema.tasks);
      const taskById = new Map(taskRows.map((t) => [t.id, t]));
      const allEntries = await db.select().from(schema.threadEntries);
      const now = new Date();
      const budgets: BudgetOut[] = [];
      for (const row of budgetRows) {
        const task = taskById.get(row.taskId);
        if (!task) continue;
        budgets.push(
          computeBudgetOut(
            row,
            task,
            allEntries.filter((e) => e.taskId === row.taskId),
            now,
          ),
        );
      }
      return { budgets, generatedAt: now.toISOString() };
    },
  }),

  acknowledgeBudgetTrip: defineAction({
    description:
      "Acknowledges a currently-tripped budget: records the trip on the task's thread as a lane_action-style dispatch entry stating the breach and the numbers, that the owning lane is to pause, and that this Space cannot itself stop another lane's work — no automatic status change is applied by the breaker or by this acknowledgement. Refuses when the budget is not currently tripped. Returns the created entry id.",
    request: z.object({ budgetId: z.number().int().positive() }),
    response: acknowledgeBudgetTripResponse,
    handler: async (ctx, args): Promise<AcknowledgeBudgetTripResponse> => {
      // The acknowledgement dispatches a pause instruction to the
      // owning lane as a user-authored entry — an owner act (PR #135
      // review F-48), gated like dispatchLaneAction.
      const db = ctx.db<typeof schema>();
      const [budget] = await db
        .select()
        .from(schema.budgets)
        .where(eq(schema.budgets.id, args.budgetId));
      if (!budget) throw new Error("That budget no longer exists.");
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, budget.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, budget.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const out = computeBudgetOut(budget, task, entryRows);
      if (out.state !== "tripped") {
        throw new Error("This budget is not currently tripped, so there is no trip to acknowledge.");
      }
      const u = out.usage;
      const numbers =
        `Usage at acknowledgement: ${u.callCount} tool calls (budget ${budget.maxCalls === null ? "no limit set" : budget.maxCalls}), ` +
        `error rate ${u.errorRate === null ? "n/a — no completed calls" : `${(u.errorRate * 100).toFixed(1)}% from ${u.errorCalls} of ${u.completedCalls} completed calls`} (budget ${budget.maxErrorRate === null ? "no limit set" : `${(budget.maxErrorRate * 100).toFixed(1)}%`}), ` +
        `elapsed ${u.elapsedMinutes} minutes since the budget was set (budget ${budget.maxDurationMinutes === null ? "no limit set" : `${budget.maxDurationMinutes} minutes`}).`;
      const body =
        `Budget circuit breaker TRIPPED — acknowledged. Breach: ${out.breachedDetail ?? "a budget limit was exceeded"}. ${numbers} ` +
        `Dispatch: the owning lane is to pause this programme. This is recorded as a lane_action-style dispatch entry, because this Space cannot itself stop another lane's work — no automatic status change has been applied by the breaker or by this acknowledgement, and the pause takes effect only when the owning lane picks up this dispatch via the reconcile/sentinel path.`;
      const entryId = await appendEntry(ctx, {
        taskId: budget.taskId,
        kind: "lane_action",
        author: "user",
        body,
      });
      ctx.invalidateQueries({
        queryKeys: [["budgets"], ["task", budget.taskId], ["tasks"]],
      });
      return {
        entryId,
        budgetId: budget.id,
        taskId: budget.taskId,
        breachedMetric: out.breachedMetric,
        breachedDetail: out.breachedDetail,
      };
    },
  }),

  deleteTask: defineAction({
    description: "Deletes a task together with its waves and its whole thread.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      // Deletion is backup-proof erasure (F-21), so it is an owner
      // act (PR #135 review F-51): only an owner principal may
      // destroy a programme's record.
      const db = ctx.db<typeof schema>();
      // Deletion removes the task's data in full (PR #135 review F-2):
      // every per-task table is cleared in the same batch, so no orphaned
      // evidence, decisions, subscriptions, links, snapshots, graphs or
      // trees remain listable under the deleted task's id. (Bus events
      // and dead letters are the estate-wide log and stay: their global
      // sequence is shared state, not the task's own data.)
      const statements: BatchItem<"sqlite">[] = [
        db.delete(schema.threadEntries).where(eq(schema.threadEntries.taskId, args.taskId)),
        db.delete(schema.waves).where(eq(schema.waves.taskId, args.taskId)),
        db.delete(schema.approvals).where(eq(schema.approvals.taskId, args.taskId)),
        db.delete(schema.budgets).where(eq(schema.budgets.taskId, args.taskId)),
        db.delete(schema.evidence).where(eq(schema.evidence.taskId, args.taskId)),
        db.delete(schema.decisions).where(eq(schema.decisions.taskId, args.taskId)),
        db.delete(schema.subscriptions).where(eq(schema.subscriptions.taskId, args.taskId)),
        db.delete(schema.searchFilters).where(eq(schema.searchFilters.taskId, args.taskId)),
        db.delete(schema.swarmLinks).where(eq(schema.swarmLinks.taskId, args.taskId)),
        db.delete(schema.substrateLinks).where(eq(schema.substrateLinks.taskId, args.taskId)),
        db.delete(schema.substrateEvents).where(eq(schema.substrateEvents.taskId, args.taskId)),
        db.delete(schema.ciSnapshots).where(eq(schema.ciSnapshots.taskId, args.taskId)),
        db.delete(schema.upliftGraphs).where(eq(schema.upliftGraphs.taskId, args.taskId)),
        db.delete(schema.issueTrees).where(eq(schema.issueTrees.taskId, args.taskId)),
        db.delete(schema.tasks).where(eq(schema.tasks.id, args.taskId)),
        // Tombstone (PR #135 review F-61): restoreBackup refuses this
        // id forever, independent of any snapshot's contents.
        db
          .insert(schema.deletedTasks)
          .values({ taskId: args.taskId, deletedAt: new Date() })
          .onConflictDoNothing(),
      ];
      // Backups must not defeat deletion (PR #135 review F-21): scrub
      // the task — its row, waves, entries and saved filters — out of
      // every stored snapshot payload in the same batch, so a later
      // restoreBackup cannot resurrect it with its original ids and
      // audit-chain hashes. Other tasks' backup content is untouched.
      // An unparseable payload restores nothing anyway, so it is left.
      const snapshotRows = await db.select().from(schema.snapshots);
      for (const snap of snapshotRows) {
        let parsed: {
          tasks?: { id: number }[];
          waves?: { taskId: number }[];
          entries?: { taskId: number }[];
          searchFilters?: { taskId: number | null }[];
          trackerSyncs?: { taskId: number }[];
          evidence?: { taskId: number }[];
        };
        try {
          parsed = JSON.parse(snap.payload) as typeof parsed;
        } catch {
          continue;
        }
        const before = JSON.stringify(parsed);
        if (Array.isArray(parsed.tasks)) parsed.tasks = parsed.tasks.filter((t) => t.id !== args.taskId);
        if (Array.isArray(parsed.waves)) parsed.waves = parsed.waves.filter((w) => w.taskId !== args.taskId);
        if (Array.isArray(parsed.entries)) parsed.entries = parsed.entries.filter((e) => e.taskId !== args.taskId);
        if (Array.isArray(parsed.searchFilters)) {
          parsed.searchFilters = parsed.searchFilters.filter((f) => f.taskId !== args.taskId);
        }
        // The payload's flat trackerSyncs list is keyed by taskId too
        // (PR #135 review F-31): the deleted task's Linear/Notion
        // identifiers, URLs and notes leave with everything else.
        if (Array.isArray(parsed.trackerSyncs)) {
          parsed.trackerSyncs = parsed.trackerSyncs.filter((t) => t.taskId !== args.taskId);
        }
        if (Array.isArray(parsed.evidence)) {
          parsed.evidence = parsed.evidence.filter((ev) => ev.taskId !== args.taskId);
        }
        const after = JSON.stringify(parsed);
        if (after !== before) {
          statements.push(
            db
              .update(schema.snapshots)
              .set({ payload: after })
              .where(eq(schema.snapshots.id, snap.id)),
          );
        }
      }
      const [firstStatement, ...restStatements] = statements;
      if (firstStatement) await db.batch([firstStatement, ...restStatements]);
      invalidateTask(ctx, args.taskId);
      return { ok: true };
    },
  }),

  getFleetDigest: defineAction({
    description:
      "Generates a fleet briefing computed at read time from Space data — nothing is stored. The period is 'today' (the current Australia/Sydney calendar day, the default) or 'last24h' (the trailing 24 hours). Returns the waves landed in the period (each citing its evidence entry id), the tasks that entered blocked in the period (with their latest block excerpt and evidence entry ids), the needs-you items (pending stored approvals plus derived owner-decision items, with stored/derived/total counts), the tasks completed in the period, and a one-line fleet state summary with counts by status.",
    request: z.object({
      period: digestPeriod.default("today"),
    }),
    response: z.object({ digest: fleetDigest }),
    handler: async (ctx, args): Promise<{ digest: FleetDigest }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const approvalRows = await db.select().from(schema.approvals);
      return {
        digest: computeFleetDigest(
          taskRows,
          waveRows,
          entryRows,
          approvalRows,
          args.period,
          new Date(),
        ),
      };
    },
  }),

  recordDigest: defineAction({
    description:
      "Appends the fleet digest for the given period ('today' — the current Australia/Sydney calendar day — by default, or 'last24h') to one task's thread as a formatted note entry, and returns the new entry id plus the digest itself. This is how a scheduled briefing lands on a programme thread: the scheduling is done by the coordinator's cron outside this Space, and the recorded entry states that it was recorded via recordDigest — this Space has no built-in scheduler.",
    request: z.object({
      taskId: z.number().int().positive(),
      period: digestPeriod.default("today"),
    }),
    response: z.object({ entryId: z.number(), digest: fleetDigest }),
    handler: async (
      ctx,
      args,
    ): Promise<{ entryId: number; digest: FleetDigest }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const approvalRows = await db.select().from(schema.approvals);
      const digest = computeFleetDigest(
        taskRows,
        waveRows,
        entryRows,
        approvalRows,
        args.period,
        new Date(),
      );
      const entryId = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "note",
        author: "agent",
        body: formatDigestBody(digest),
      });
      invalidateTask(ctx, args.taskId);
      return { entryId, digest };
    },
  }),

  attachEvidence: defineAction({
    description:
      "Pins a piece of gate evidence to one specific thread entry: a receipt, CI run, PR, link, or other note, with a label and a URL and/or a text value (at least one of the two is required). The URL is stored exactly as given — the Space never fetches or validates it as live — and the thread renders it as an evidence chip under that entry.",
    request: z.object({
      entryId: z.number().int().positive(),
      kind: evidenceKind,
      label: z.string().trim().min(1).max(200),
      url: httpUrl.optional(),
      textValue: z.string().trim().max(4000).optional(),
    }),
    response: z.object({ evidence: evidenceOut }),
    async handler(ctx, args) {
      const url = args.url?.trim() ? args.url.trim() : null;
      const textValue = args.textValue?.trim() ? args.textValue.trim() : null;
      if (url === null && textValue === null) {
        throw new Error("Evidence needs a URL or a text value — attach one (or both).");
      }
      const db = ctx.db<typeof schema>();
      const [entry] = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.id, args.entryId));
      if (!entry) throw new Error("That thread entry no longer exists.");
      const [row] = await db
        .insert(schema.evidence)
        .values({
          entryId: entry.id,
          taskId: entry.taskId,
          kind: args.kind,
          label: args.label,
          url,
          textValue,
        })
        .returning();
      if (!row) throw new Error("The evidence could not be saved.");
      await emitEvent(ctx, entry.taskId, "evidence.attached", {
        taskId: entry.taskId,
        evidenceId: row.id,
        entryId: entry.id,
        kind: args.kind,
        label: args.label,
      });
      invalidateTask(ctx, entry.taskId);
      return { evidence: toEvidenceOut(row) };
    },
  }),

  listEvidence: defineAction({
    description:
      "Lists gate evidence attachments: by entryId (evidence pinned to one thread entry), by taskId (every attachment across a task's thread), or with neither (all evidence in the Space), oldest first.",
    request: z.object({
      entryId: z.number().int().positive().optional(),
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ evidence: z.array(evidenceOut) }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      let rows = await db
        .select()
        .from(schema.evidence)
        .orderBy(asc(schema.evidence.id));
      if (args.entryId !== undefined) rows = rows.filter((r) => r.entryId === args.entryId);
      if (args.taskId !== undefined) rows = rows.filter((r) => r.taskId === args.taskId);
      return { evidence: rows.map(toEvidenceOut) };
    },
  }),

  runVerification: defineAction({
    description:
      "Independent verifier: samples up to N done claims across the fleet (waves marked done and tasks marked done; N defaults to 10) and checks whether the record supports each one — an ok tool call at or before the done entry, an evidence attachment on the done entry or anywhere in the task, or an update citing a receipt, merge, or PR reference ('PR #', 'merged', 'receipt', 'exit 0', or a URL). Returns the full report with each claim supported (with the supporting entry/evidence ids) or UNSUPPORTED (with the reason). When taskId is given, the summary — verdict counts plus the unsupported list — is also recorded as a note entry on that task's thread. It never marks anything down and never changes a status; it flags only.",
    request: z.object({
      sampleSize: z.number().int().min(1).max(50).default(10),
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ report: verificationReport }),
    handler: async (
      ctx,
      args,
    ): Promise<{ report: VerificationReport }> => {
      const db = ctx.db<typeof schema>();
      let hostTask: TaskRow | undefined;
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
        hostTask = task;
      }
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const evidenceRows = await db.select().from(schema.evidence);
      const allClaims = collectDoneClaims(taskRows, waveRows, entryRows);
      const sampled = allClaims.slice(0, args.sampleSize);
      const claims = sampled.map((claim) =>
        verifyClaim(
          claim,
          entryRows.filter((e) => e.taskId === claim.task.id),
          evidenceRows.filter((ev) => ev.taskId === claim.task.id),
        ),
      );
      const supportedCount = claims.filter((c) => c.verdict === "supported").length;
      const baseReport: Omit<VerificationReport, "recordedEntryId"> = {
        sampleSize: args.sampleSize,
        totalClaims: allClaims.length,
        sampledClaims: claims.length,
        supportedCount,
        unsupportedCount: claims.length - supportedCount,
        claims,
      };
      let recordedEntryId: number | null = null;
      if (hostTask) {
        recordedEntryId = await appendEntry(ctx, {
          taskId: hostTask.id,
          kind: "note",
          author: "agent",
          body: formatVerificationBody(baseReport),
        });
        invalidateTask(ctx, hostTask.id);
      }
      return { report: { ...baseReport, recordedEntryId } };
    },
  }),

  recordDecision: defineAction({
    description:
      "Appends an immutable ruling to the decision log: the ruling text, its context, optionally the task it belongs to (omit for a fleet-wide ruling) and optionally the thread entry that evidences it (sourceEntryId). Owner-gated: recording requires an owner principal, and decidedBy is stamped from the verified caller (the supplied decidedBy is preserved only as a 'recorded as' suffix). Decisions are append-only: there is deliberately no update or delete action for them. When only a sourceEntryId is given, the decision is filed under that entry's task.",
    request: z.object({
      taskId: z.number().int().positive().nullable().optional(),
      ruling: z.string().trim().min(1).max(4000),
      context: z.string().trim().max(8000).default(""),
      decidedBy: z.string().trim().min(1).max(200),
      sourceEntryId: z.number().int().positive().nullable().optional(),
    }),
    response: z.object({ decision: decisionOut }),
    handler: async (ctx, args): Promise<{ decision: DecisionOut }> => {
      // The decision log is append-only and cited as the authoritative
      // ruling record, so recording requires an owner principal and
      // decidedBy is stamped from the verified caller (PR #135 review
      // F-49) — a caller-supplied attribution is kept only as a
      // recorded-as suffix, never as the decider of record.
      const principal = requireOwnerPrincipal(ctx, "recordDecision");
      const decidedBy =
        args.decidedBy && args.decidedBy !== principal.label
          ? `${principal.label} — recorded as: ${args.decidedBy}`
          : principal.label;
      const db = ctx.db<typeof schema>();
      let taskId: number | null = args.taskId ?? null;
      if (taskId !== null) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const sourceEntryId = args.sourceEntryId ?? null;
      if (sourceEntryId !== null) {
        const [entry] = await db
          .select()
          .from(schema.threadEntries)
          .where(eq(schema.threadEntries.id, sourceEntryId));
        if (!entry) throw new Error("That thread entry no longer exists.");
        if (taskId !== null && entry.taskId !== taskId) {
          throw new Error("That source entry belongs to a different task.");
        }
        if (taskId === null) taskId = entry.taskId;
      }
      const [row] = await db
        .insert(schema.decisions)
        .values({
          taskId,
          ruling: args.ruling,
          context: args.context,
          decidedBy,
          sourceEntryId,
        })
        .returning();
      if (!row) throw new Error("recordDecision: insert returned no rows");
      await emitEvent(ctx, row.taskId, "decision.recorded", {
        taskId: row.taskId,
        decisionId: row.id,
        ruling: args.ruling,
        decidedBy,
      });
      const taskRows = await db.select().from(schema.tasks);
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      ctx.invalidateQueries({ queryKeys: [["decisions"]] });
      if (taskId !== null) invalidateTask(ctx, taskId);
      return {
        decision: toDecisionOut(
          row,
          row.taskId !== null ? (titles.get(row.taskId) ?? null) : null,
        ),
      };
    },
  }),

  listDecisions: defineAction({
    description:
      "Lists the decision log, newest first: every recorded ruling with its context, who decided it, when, the task it belongs to (null for fleet-wide rulings) and its source entry when one was recorded. With taskId, only that task's decisions are returned. Decisions are immutable — this log has no update or delete path.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: z.object({ decisions: z.array(decisionOut) }),
    handler: async (ctx, args): Promise<{ decisions: DecisionOut[] }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks);
      const titles = new Map(taskRows.map((t) => [t.id, t.title]));
      let rows = await db
        .select()
        .from(schema.decisions)
        .orderBy(desc(schema.decisions.id));
      if (args.taskId !== undefined) {
        rows = rows.filter((r) => r.taskId === args.taskId);
      }
      return {
        decisions: rows.map((r) =>
          toDecisionOut(r, r.taskId !== null ? (titles.get(r.taskId) ?? null) : null),
        ),
      };
    },
  }),

  runProbe: defineAction({
    description:
      "Runs the Space regression watch: synthetic self-checks against the Space's own machinery — (a) chain integrity via the verifyChain logic over one chained task (task 14 if chained, else the first chained task), (b) action round-trip: the task counts from the task list, fleet telemetry totals and fleet-health rows must agree, (c) scaffold dry-check: at least one task carries waves and a prompt (structural only, creates nothing), (d) data integrity: no task has more done waves than total, no entry or wave references a missing task. The result is stored in the probes table and returned with per-check pass/fail and evidence. When taskId is given, a summary entry is also recorded on that task's thread.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: z.object({ probe: probeOut }),
    handler: async (ctx, args): Promise<{ probe: ProbeOut }> => {
      const db = ctx.db<typeof schema>();
      let hostTask: TaskRow | undefined;
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
        hostTask = task;
      }
      const checks = await computeProbeChecks(ctx);
      const passedCount = checks.filter((c) => c.passed).length;
      const totalCount = checks.length;
      const health: "operational" | "degraded" =
        passedCount === totalCount ? "operational" : "degraded";
      const summary = `${passedCount}/${totalCount} checks passed — Space health: ${health}`;
      const [row] = await db
        .insert(schema.probes)
        .values({ checks, summary, passedCount, totalCount, health })
        .returning();
      if (!row) throw new Error("runProbe: insert returned no rows");
      const probe = toProbeOut(row);
      ctx.invalidateQueries({ queryKeys: [["probe-status"], ["decisions"]] });
      if (hostTask) {
        await appendEntry(ctx, {
          taskId: hostTask.id,
          kind: "note",
          author: "agent",
          body: formatProbeBody(probe),
        });
        invalidateTask(ctx, hostTask.id);
      }
      return { probe };
    },
  }),

  getProbeStatus: defineAction({
    description:
      "Returns the latest regression-probe result plus the Space's health line derived from it: 'operational' when the latest probe passed every check, 'degraded' when any check failed. When no probe has ever run, latest is null, health is 'no-probe' and the health line says 'no probe run yet' rather than claiming health.",
    request: z.object({}),
    response: z.object({
      latest: probeOut.nullable(),
      health: z.enum(["operational", "degraded", "no-probe"]),
      healthLine: z.string(),
      hasProbe: z.boolean(),
    }),
    handler: async (
      ctx,
    ): Promise<{
      latest: ProbeOut | null;
      health: "operational" | "degraded" | "no-probe";
      healthLine: string;
      hasProbe: boolean;
    }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.probes)
        .orderBy(desc(schema.probes.id))
        .limit(1);
      if (!row) {
        return {
          latest: null,
          health: "no-probe",
          healthLine:
            "No probe run yet — Space health has not been measured. Run a probe to check the Space's own machinery.",
          hasProbe: false,
        };
      }
      const latest = toProbeOut(row);
      const failedCount = latest.totalCount - latest.passedCount;
      return {
        latest,
        health: latest.health,
        healthLine:
          latest.health === "operational"
            ? `Space health: operational — the latest probe (run ${latest.createdAt}) passed all ${latest.totalCount} checks.`
            : `Space health: degraded — the latest probe (run ${latest.createdAt}) failed ${failedCount} of ${latest.totalCount} checks. See the per-check evidence below.`,
        hasProbe: true,
      };
    },
  }),

  getStatusPage: defineAction({
    description:
      "Returns the sanitised stakeholder status page for one programme: title, derived status and status line, wave progress (done/total plus each wave's title and status), last activity time, the current block summary when the programme is blocked (from the latest status entry, truncated), and milestones (waves done with their completion times). It never includes raw or uplifted prompts, tool-call bodies or results, other entry bodies, or tracker internals, and every string passes a redaction pass that replaces credential-shaped strings (sk-, ghp_, AKIA, password, token= and similar) with [redacted].",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({ page: statusPageOut }),
    handler: async (ctx, args): Promise<{ page: StatusPageOut }> => {
      // The payload is built by buildStatusPage (shared with
      // getProgrammePack) so the sanitisation can never drift between
      // the status page and the programme pack.
      return { page: await buildStatusPage(ctx, args.taskId) };
    },
  }),

  getBridgeStatus: defineAction({
    description:
      "Returns the fixed, honest registry of channels programme events can be mirrored to: main chat (connected — the reconcile/sentinel path posts block notices there), in-Space thread replies (connected — since Wave 26 replies are emitted as owner.reply_received bus events the moment they land and are listed by listUserReplies for the owning lane, which the reconcile path routes from), WhatsApp (linked as a channel as of 2026-12-17, notification consumer pending at Wave 44), and Slack, email, Discord and Telegram as not connected. No channel is ever reported as bridged when it is not.",
    request: z.object({}),
    response: z.object({ channels: z.array(bridgeChannelOut) }),
    handler: async (): Promise<{ channels: BridgeChannelOut[] }> => {
      return { channels: BRIDGE_REGISTRY };
    },
  }),

  subscribe: defineAction({
    description:
      "Creates a subscription: a named subscriber following one task for milestones and/or blocks — the only two event classes that exist. The subscription's feed is computed from the task's status entries dated at or after the subscription was created.",
    request: z.object({
      taskId: z.number().int().positive(),
      subscriber: z.string().trim().min(1).max(120),
      events: z.array(subscriptionEventClass).min(1).max(2),
    }),
    response: z.object({ subscription: subscriptionOut }),
    handler: async (ctx, args): Promise<{ subscription: SubscriptionOut }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const events = [...new Set(args.events)];
      const [row] = await db
        .insert(schema.subscriptions)
        .values({ taskId: args.taskId, subscriber: args.subscriber, events })
        .returning();
      if (!row) throw new Error("subscribe: insert returned no rows");
      ctx.invalidateQueries({ queryKeys: [["subscriptions"]] });
      return { subscription: toSubscriptionOut(row, task.title) };
    },
  }),

  listSubscriptions: defineAction({
    description:
      "Lists subscriptions, newest first, optionally filtered to one task. Each row carries the task title, the subscriber label, the event classes followed, and when the subscription was created.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: z.object({ subscriptions: z.array(subscriptionOut) }),
    handler: async (ctx, args): Promise<{ subscriptions: SubscriptionOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = args.taskId
        ? await db
            .select()
            .from(schema.subscriptions)
            .where(eq(schema.subscriptions.taskId, args.taskId))
            .orderBy(desc(schema.subscriptions.id))
        : await db
            .select()
            .from(schema.subscriptions)
            .orderBy(desc(schema.subscriptions.id));
      const taskRows = await db.select().from(schema.tasks);
      const titleById = new Map(taskRows.map((t) => [t.id, t.title]));
      return {
        subscriptions: rows.map((r) =>
          toSubscriptionOut(r, titleById.get(r.taskId) ?? `Task #${r.taskId}`),
        ),
      };
    },
  }),

  unsubscribe: defineAction({
    description: "Removes one subscription by id.",
    request: z.object({ subscriptionId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.subscriptions)
        .where(eq(schema.subscriptions.id, args.subscriptionId));
      if (!row) throw new Error("That subscription no longer exists.");
      await db
        .delete(schema.subscriptions)
        .where(eq(schema.subscriptions.id, args.subscriptionId));
      ctx.invalidateQueries({ queryKeys: [["subscriptions"]] });
      return { ok: true };
    },
  }),

  getSubscriptionFeed: defineAction({
    description:
      "Returns one subscription's real event feed: the milestone and block events for its task since the subscription was created, computed from the task's status entries (a wave transition to done is a milestone; a wave transition to blocked or a task status set to blocked is a block), filtered to the event classes the subscription follows. Summaries are redacted with the same pass as the status page.",
    request: z.object({ subscriptionId: z.number().int().positive() }),
    response: z.object({
      subscription: subscriptionOut,
      events: z.array(feedEventOut),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ subscription: SubscriptionOut; events: FeedEventOut[] }> => {
      const db = ctx.db<typeof schema>();
      const [sub] = await db
        .select()
        .from(schema.subscriptions)
        .where(eq(schema.subscriptions.id, args.subscriptionId));
      if (!sub) throw new Error("That subscription no longer exists.");
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, sub.taskId));
      const followed = normalizeSubscriptionEvents(sub.events);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, sub.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const events: FeedEventOut[] = [];
      for (const e of entryRows) {
        if (e.kind !== "status") continue;
        if (e.createdAt.getTime() < sub.createdAt.getTime()) continue;
        const type = classifyStatusEntry(e.body);
        if (!type || !followed.includes(type)) continue;
        events.push({
          entryId: e.id,
          type,
          summary: truncateText(redactSecrets(e.body), 240),
          at: e.createdAt.toISOString(),
        });
      }
      return {
        // Peer-readable: the stored label and title are caller text too.
        subscription: toSubscriptionOut(
          { ...sub, subscriber: redactSecrets(sub.subscriber) },
          task ? redactSecrets(task.title) : `Task #${sub.taskId}`,
        ),
        events,
      };
    },
  }),

  generatePostmortem: defineAction({
    description:
      "Builds a structured post-mortem draft for one task from its own record only — timeline (created, waves done/total with completion times, total duration), blocked periods with excerpts and durations where derivable, decisions from the decision log plus approval resolutions recorded on-thread, gate/verification history (verification and probe runs recorded on-thread and the audit-chain status where a chain exists), and an extractive lessons section listing verbatim-shortened block and failure excerpts. The draft's first line states that lessons are extracted, not authored. Read-only: nothing is stored and no entry is created.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({ postmortem: postmortemOut }),
    handler: async (ctx, args): Promise<{ postmortem: PostmortemOut }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const decisionRows = await db.select().from(schema.decisions);
      const approvalRows = await db.select().from(schema.approvals);
      const postmortem = await buildPostmortem(
        task,
        waveRows,
        entryRows,
        decisionRows,
        approvalRows,
      );
      return { postmortem };
    },
  }),

  recordPostmortem: defineAction({
    description:
      "Generates the task's post-mortem draft (the same draft generatePostmortem returns) and appends it to the task's thread as a formatted note entry. This is how completion triggers a post-mortem: the coordinator calls this action when a programme completes — there is no in-Space completion trigger — and the recorded entry says it was recorded via recordPostmortem. Returns the new entry id and the draft that was recorded.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({
      entryId: z.number(),
      postmortem: postmortemOut,
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ entryId: number; postmortem: PostmortemOut }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const decisionRows = await db.select().from(schema.decisions);
      const approvalRows = await db.select().from(schema.approvals);
      const postmortem = await buildPostmortem(
        task,
        waveRows,
        entryRows,
        decisionRows,
        approvalRows,
      );
      const entryId = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "note",
        author: "agent",
        body: `Recorded via recordPostmortem — the coordinator calls this when a programme completes; there is no in-Space completion trigger.\n\n${postmortem.draftText}`,
      });
      invalidateTask(ctx, args.taskId);
      return { entryId, postmortem };
    },
  }),

  minePatterns: defineAction({
    description:
      "Mines patterns across all tasks at read time and creates nothing: blocked status entries and error tool calls are scanned for shared key terms (realm, pre-flight, ci, review, disk, gate, sandbox, daemon, merge, timeout, token, build, auth, database, network, version, deploy, permission), and each term affecting at least two distinct programmes is returned as a cluster with the term, the affected task ids/titles, the occurrence count, and the evidence entry ids with excerpts. Every cluster is framed as a candidate systemic fix — surfaced for the owner, NOT commissioned.",
    request: z.object({}),
    response: z.object({
      clusters: z.array(patternCluster),
      framing: z.string(),
      totalTasksScanned: z.number(),
      totalEntriesScanned: z.number(),
      generatedAt: z.string(),
    }),
    handler: async (
      ctx,
    ): Promise<{
      clusters: PatternCluster[];
      framing: string;
      totalTasksScanned: number;
      totalEntriesScanned: number;
      generatedAt: string;
    }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const { clusters, scannedEntries } = computePatternClusters(taskRows, entryRows);
      return {
        clusters,
        framing: PATTERN_FRAMING,
        totalTasksScanned: taskRows.length,
        totalEntriesScanned: scannedEntries,
        generatedAt: new Date().toISOString(),
      };
    },
  }),

  saveDashboard: defineAction({
    description:
      "Saves a custom dashboard's config: a name, the pinned task ids, and the widget selection from the fixed set (fleetHealth, telemetry, anomalies, digestSummary, patterns). With an id it updates that dashboard; without one it creates a new dashboard. Only config is stored — every widget's data is computed live when the dashboard is viewed. Pinned task ids must name tasks that exist.",
    request: z.object({
      id: z.number().int().positive().optional(),
      name: z.string().trim().min(1).max(120),
      pinnedTaskIds: z.array(z.number().int().positive()).max(60).default([]),
      widgets: z.array(dashboardWidget).min(1).max(5),
    }),
    response: z.object({ dashboard: dashboardOut }),
    handler: async (ctx, args): Promise<{ dashboard: DashboardOut }> => {
      const db = ctx.db<typeof schema>();
      const pinnedTaskIds = [...new Set(args.pinnedTaskIds)];
      const widgets = [...new Set(args.widgets)];
      if (pinnedTaskIds.length > 0) {
        const taskRows = await db.select().from(schema.tasks);
        const existing = new Set(taskRows.map((t) => t.id));
        const missing = pinnedTaskIds.filter((id) => !existing.has(id));
        if (missing.length > 0) {
          throw new Error(
            `These pinned task ids no longer exist: ${missing.join(", ")}. Unpin them and save again.`,
          );
        }
      }
      if (args.id !== undefined) {
        const [existing] = await db
          .select()
          .from(schema.dashboards)
          .where(eq(schema.dashboards.id, args.id));
        if (!existing) throw new Error("That dashboard no longer exists.");
        const [row] = await db
          .update(schema.dashboards)
          .set({ name: args.name, pinnedTaskIds, widgets, updatedAt: new Date() })
          .where(eq(schema.dashboards.id, args.id))
          .returning();
        if (!row) throw new Error("saveDashboard: update returned no rows");
        ctx.invalidateQueries({ queryKeys: [["dashboards"]] });
        return { dashboard: toDashboardOut(row) };
      }
      const [row] = await db
        .insert(schema.dashboards)
        .values({ name: args.name, pinnedTaskIds, widgets })
        .returning();
      if (!row) throw new Error("saveDashboard: insert returned no rows");
      ctx.invalidateQueries({ queryKeys: [["dashboards"]] });
      return { dashboard: toDashboardOut(row) };
    },
  }),

  listDashboards: defineAction({
    description:
      "Lists saved custom dashboards, oldest first: each dashboard's name, pinned task ids, and widget selection. Config only — the Dashboards view joins the pins against live task data and computes each selected widget live at render time.",
    request: z.object({}),
    response: z.object({ dashboards: z.array(dashboardOut) }),
    handler: async (ctx): Promise<{ dashboards: DashboardOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.dashboards)
        .orderBy(asc(schema.dashboards.id));
      return { dashboards: rows.map(toDashboardOut) };
    },
  }),

  deleteDashboard: defineAction({
    description:
      "Deletes one saved dashboard by id. Only the dashboard's config is removed — the pinned tasks, their waves and threads, and every widget's underlying data are untouched.",
    request: z.object({ dashboardId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.dashboards)
        .where(eq(schema.dashboards.id, args.dashboardId));
      if (!row) throw new Error("That dashboard no longer exists.");
      await db
        .delete(schema.dashboards)
        .where(eq(schema.dashboards.id, args.dashboardId));
      ctx.invalidateQueries({ queryKeys: [["dashboards"]] });
      return { ok: true };
    },
  }),

  getProgrammePack: defineAction({
    description:
      "Returns the self-contained programme pack (dossier) for one task: the sanitised status page payload (built by the same buildStatusPage as getStatusPage, so stakeholder-visible summary fields carry exactly the status page's sanitisation), the waves with created/updated/completion times, the post-mortem draft (the same buildPostmortem generatePostmortem returns), the task's decision-log entries, its evidence list, and the audit-chain status (head hash plus a verified line when a chain exists, from the verifyChain logic). The decisions and evidence sections are the full record and are labelled 'full record — Space members' via fullRecordLabel. Read-only: nothing is stored.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.object({ pack: programmePack }),
    handler: async (ctx, args): Promise<{ pack: ProgrammePack }> => {
      // The pack embeds the full decision log and evidence record
      // (PR #135 review F-66): the 'Space members' label is enforced
      // by the same owner gate as the other full-record surfaces.
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const statusPage = await buildStatusPage(ctx, args.taskId);
      const waveRows = (
        await db.select().from(schema.waves).where(eq(schema.waves.taskId, args.taskId))
      ).sort((a, b) => a.position - b.position);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .where(eq(schema.threadEntries.taskId, args.taskId))
        .orderBy(asc(schema.threadEntries.id));
      const decisionRows = await db.select().from(schema.decisions);
      const approvalRows = await db.select().from(schema.approvals);
      const postmortem = await buildPostmortem(
        task,
        waveRows,
        entryRows,
        decisionRows,
        approvalRows,
      );
      const completedByPosition = new Map(
        postmortem.timeline.waves.map((w) => [w.position, w.completedAt]),
      );
      const titleByPosition = new Map(statusPage.waves.map((w) => [w.position, w.title]));
      const waves: PackWave[] = waveRows.map((w) => ({
        position: w.position,
        title: titleByPosition.get(w.position) ?? redactSecrets(w.title),
        status: w.status,
        createdAt: w.createdAt.toISOString(),
        updatedAt: w.updatedAt.toISOString(),
        completedAt: completedByPosition.get(w.position) ?? null,
      }));
      const decisions = decisionRows
        .filter((d) => d.taskId === args.taskId)
        .sort((a, b) => a.id - b.id)
        .map((d) => toDecisionOut(d, task.title));
      const evidenceRows = await db
        .select()
        .from(schema.evidence)
        .where(eq(schema.evidence.taskId, args.taskId))
        .orderBy(asc(schema.evidence.id));
      const state = chainStateOf(task, entryRows);
      let chain: PackChainStatus;
      if (!state.started) {
        chain = {
          started: false,
          headHash: null,
          headEntryId: null,
          genesisEntryId: null,
          chainedCount: 0,
          verified: null,
          verifiedLine: "No audit chain has been started for this programme.",
        };
      } else {
        const ver = await computeVerification(task, entryRows);
        chain = {
          started: true,
          headHash: state.headHash,
          headEntryId: state.headEntryId,
          genesisEntryId: state.genesisEntryId,
          chainedCount: state.chainedCount,
          verified: ver.ok,
          verifiedLine: ver.ok
            ? `Chain verified — ${ver.entriesChecked} chained entr${ver.entriesChecked === 1 ? "y" : "ies"} checked from genesis entry #${ver.genesisEntryId ?? "?"}, head ${ver.headHash ? `${ver.headHash.slice(0, 16)}…` : "n/a"}.`
            : `Chain verification FAILED — reason "${ver.reason ?? "unknown"}", first failing entry ${ver.firstMismatchEntryId !== null ? `#${ver.firstMismatchEntryId}` : "n/a"}, ${ver.entriesChecked} entr${ver.entriesChecked === 1 ? "y" : "ies"} checked.`,
        };
      }
      return {
        pack: {
          taskId: task.id,
          generatedAt: new Date().toISOString(),
          statusPage,
          waves,
          postmortem,
          decisions,
          evidence: evidenceRows.map(toEvidenceOut),
          chain,
          fullRecordLabel: "full record — Space members",
        },
      };
    },
  }),

  saveTemplate: defineAction({
    description:
      "Saves a programme template: a name, a shape (takeover, fix-forward, migration, or custom), the ordered wave titles, and optional notes. Templates are data only — they feed the scaffold-programme.py wave list when the coordinator scaffolds a new programme; the Space cannot run the script itself. User-saved templates are stored with seeded: false.",
    request: z.object({
      name: z.string().trim().min(1).max(120),
      shape: templateShape,
      waveTitles: z.array(z.string().trim().min(1).max(200)).min(1).max(40),
      notes: z.string().trim().max(2000).optional(),
    }),
    response: z.object({ template: templateOut }),
    handler: async (ctx, args): Promise<{ template: TemplateOut }> => {
      const db = ctx.db<typeof schema>();
      await ensureSeededTemplates(ctx);
      // Template names are unique (migration 0030) — refuse a
      // duplicate with a clear message instead of a constraint error.
      const [dupe] = await db
        .select({ id: schema.templates.id })
        .from(schema.templates)
        .where(eq(schema.templates.name, args.name));
      if (dupe) throw new Error(`A template named "${args.name}" already exists.`);
      const [row] = await db
        .insert(schema.templates)
        .values({
          name: args.name,
          shape: args.shape,
          waveTitles: args.waveTitles,
          notes: args.notes ?? "",
          seeded: false,
        })
        .returning();
      if (!row) throw new Error("saveTemplate: insert returned no rows");
      ctx.invalidateQueries({ queryKeys: [["templates"]] });
      return { template: toTemplateOut(row) };
    },
  }),

  listTemplates: defineAction({
    description:
      "Lists the programme templates library, oldest first. The library's first-ever read seeds the three built-in templates (takeover, fix-forward, migration) marked seeded: true — once only; a library the owner has since emptied stays empty. User-saved templates carry seeded: false. Each template is a wave list that feeds the scaffold-programme.py wave list when the coordinator scaffolds a programme — the Space cannot run the script itself.",
    request: z.object({}),
    response: z.object({ templates: z.array(templateOut) }),
    handler: async (ctx): Promise<{ templates: TemplateOut[] }> => {
      const db = ctx.db<typeof schema>();
      await ensureSeededTemplates(ctx);
      const rows = await db
        .select()
        .from(schema.templates)
        .orderBy(asc(schema.templates.id));
      return { templates: rows.map(toTemplateOut) };
    },
  }),

  deleteTemplate: defineAction({
    description:
      "Deletes one programme template by id (seeded or user-saved). Only the template is removed — no task, wave, or thread is touched. The built-ins are seeded exactly once ever (on the library's first read), so deleting every template leaves the library empty by the owner's choice — they are not seeded again.",
    request: z.object({ templateId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.templates)
        .where(eq(schema.templates.id, args.templateId));
      if (!row) throw new Error("That template no longer exists.");
      await db
        .delete(schema.templates)
        .where(eq(schema.templates.id, args.templateId));
      ctx.invalidateQueries({ queryKeys: [["templates"]] });
      return { ok: true as const };
    },
  }),

  runSelfAudit: defineAction({
    description:
      "Scans Space data quality at read time and returns the findings with counts and affected ids: orphaned waves and thread entries referencing missing tasks, tasks with no entries beyond the prompt, running tasks with no activity in 7 days (stale threads), waves marked done with no supporting entry under the verifier's support rule, tasks whose manual done status disagrees with their wave counts, and duplicate task titles. When taskId is given, a summary of the audit is also recorded as a note entry on that task's thread. The audit flags only — it changes nothing else.",
    request: z.object({ taskId: z.number().int().positive().optional() }),
    response: z.object({ report: selfAuditReport }),
    handler: async (ctx, args): Promise<{ report: SelfAuditReport }> => {
      const db = ctx.db<typeof schema>();
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const evidenceRows = await db.select().from(schema.evidence);
      const base = computeSelfAudit(taskRows, waveRows, entryRows, evidenceRows, new Date());
      let recordedEntryId: number | null = null;
      if (args.taskId !== undefined) {
        recordedEntryId = await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "agent",
          body: formatSelfAuditBody(base),
        });
        invalidateTask(ctx, args.taskId);
      }
      return { report: { ...base, recordedEntryId } };
    },
  }),

  getVoiceBriefingScript: defineAction({
    description:
      "Returns a spoken-style plain-text script of the current fleet digest (period 'today' — the current Australia/Sydney calendar day — by default, or 'last24h'): the summary counts, landed waves, blocked programmes with their block ages, and the needs-you items, written to be read aloud — short sentences, no markup, small numbers spelled out as words. The Space cannot synthesise audio: audio rendering is performed by the coordinator via the spoken-audio path and attached to the thread there. This action returns the script only and stores nothing.",
    request: z.object({ period: digestPeriod.default("today") }),
    response: z.object({
      script: z.string(),
      period: digestPeriod,
      generatedAt: z.string(),
      audioNote: z.string(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{
      script: string;
      period: DigestPeriod;
      generatedAt: string;
      audioNote: string;
    }> => {
      const db = ctx.db<typeof schema>();
      const taskRows = await db.select().from(schema.tasks).orderBy(asc(schema.tasks.id));
      const waveRows = await db.select().from(schema.waves);
      const entryRows = await db
        .select()
        .from(schema.threadEntries)
        .orderBy(asc(schema.threadEntries.id));
      const approvalRows = await db.select().from(schema.approvals);
      const digest = computeFleetDigest(
        taskRows,
        waveRows,
        entryRows,
        approvalRows,
        args.period,
        new Date(),
      );
      return {
        script: buildVoiceBriefingScript(digest),
        period: args.period,
        generatedAt: digest.generatedAt,
        audioNote:
          "This Space cannot synthesise audio. The coordinator renders this script to audio via the spoken-audio path and attaches the audio to the programme thread.",
      };
    },
  }),

  readEvents: defineAction({
    description:
      "The event bus consumption interface (transport-agnostic): returns events in global sequence order — optionally only one task's events, optionally only those after the afterGlobalSeq cursor — up to limit (default 100, max 500). Each event carries its global sequence and its per-task sequence. Consumers track their own cursor: pass the last globalSeq seen as afterGlobalSeq on the next read; nextCursor is the cursor to continue from, and hasMore says whether more events exist beyond this page.",
    request: z.object({
      taskId: z.number().int().positive().optional(),
      afterGlobalSeq: z.number().int().nonnegative().optional(),
      limit: z.number().int().min(1).max(500).default(100),
    }),
    response: z.object({
      events: z.array(busEventOut),
      nextCursor: z.number().nullable(),
      hasMore: z.boolean(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ events: BusEventOut[]; nextCursor: number | null; hasMore: boolean }> => {
      const db = ctx.db<typeof schema>();
      const conditions = [];
      if (args.taskId !== undefined) {
        conditions.push(eq(schema.busEvents.taskId, args.taskId));
      }
      if (args.afterGlobalSeq !== undefined) {
        conditions.push(gt(schema.busEvents.globalSeq, args.afterGlobalSeq));
      }
      const base = db.select().from(schema.busEvents);
      const rows = await (conditions.length > 0
        ? base.where(and(...conditions))
        : base
      )
        .orderBy(asc(schema.busEvents.globalSeq))
        .limit(args.limit + 1);
      const hasMore = rows.length > args.limit;
      const page = hasMore ? rows.slice(0, args.limit) : rows;
      const last = page[page.length - 1];
      return {
        events: page.map(toBusEventOut),
        nextCursor: last ? last.globalSeq : (args.afterGlobalSeq ?? null),
        hasMore,
      };
    },
  }),

  getEventSchema: defineAction({
    description:
      "Returns the event bus schema registry (schema v1): the transport name and its transport-agnostic note, plus for each event type its version, its payload field list with types, and the action(s) that produce it. Read-only: nothing is stored.",
    request: z.object({}),
    response: z.object({
      transport: z.string(),
      transportNote: z.string(),
      types: z.array(
        z.object({
          type: busEventType,
          version: z.number(),
          fields: z.array(z.object({ name: z.string(), type: z.string() })),
          producers: z.array(z.string()),
        }),
      ),
    }),
    handler: async (): Promise<{
      transport: string;
      transportNote: string;
      types: {
        type: BusEventType;
        version: number;
        fields: EventFieldSpec[];
        producers: string[];
      }[];
    }> => {
      return {
        transport: BUS_TRANSPORT,
        transportNote: BUS_TRANSPORT_NOTE,
        types: schema.BUS_EVENT_TYPES.map((type) => ({
          type,
          version: EVENT_SCHEMA_REGISTRY[type].version,
          fields: EVENT_SCHEMA_REGISTRY[type].fields,
          producers: EVENT_SCHEMA_REGISTRY[type].producers,
        })),
      };
    },
  }),

  getBusStats: defineAction({
    description:
      "Returns the event bus headline state for the Bus panel: the transport name and note, total events recorded, per-type counts, the latest global sequence, the dead-letter queue depth, and the bus start point (the first event's global sequence and time — events exist only from that point forward; nothing was backfilled). Read-only.",
    request: z.object({}),
    response: z.object({
      transport: z.string(),
      transportNote: z.string(),
      totalEvents: z.number(),
      perType: z.array(z.object({ type: busEventType, count: z.number() })),
      latestGlobalSeq: z.number(),
      dlqCount: z.number(),
      busStartSeq: z.number().nullable(),
      busStartedAt: z.string().nullable(),
    }),
    handler: async (
      ctx,
    ): Promise<{
      transport: string;
      transportNote: string;
      totalEvents: number;
      perType: { type: BusEventType; count: number }[];
      latestGlobalSeq: number;
      dlqCount: number;
      busStartSeq: number | null;
      busStartedAt: string | null;
    }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.busEvents)
        .orderBy(asc(schema.busEvents.globalSeq));
      const dlqRows = await db.select({ id: schema.deadLetters.id }).from(schema.deadLetters);
      const counts = new Map<BusEventType, number>();
      for (const row of rows) counts.set(row.type, (counts.get(row.type) ?? 0) + 1);
      const first = rows[0];
      const last = rows[rows.length - 1];
      return {
        transport: BUS_TRANSPORT,
        transportNote: BUS_TRANSPORT_NOTE,
        totalEvents: rows.length,
        perType: schema.BUS_EVENT_TYPES.map((type) => ({
          type,
          count: counts.get(type) ?? 0,
        })).filter((p) => p.count > 0),
        latestGlobalSeq: last ? last.globalSeq : 0,
        dlqCount: dlqRows.length,
        busStartSeq: first ? first.globalSeq : null,
        busStartedAt: first ? first.createdAt.toISOString() : null,
      };
    },
  }),

  recordTransportStatus: defineAction({
    description:
      "Records the measured NATS JetStream transport status (host VM, outside the Space) as the single current transport_status record, replacing any previous one, stamped with recordedAt. Records silently — no thread entry — unless taskId is given, in which case one note entry summarising the record is appended to that task's thread. Rejects a payload missing serverVersion or streamName. The Space's own bus writes are NOT rerouted by this action.",
    request: z.object({
      status: transportStatusInput,
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ status: transportStatusRecord }),
    handler: async (
      ctx,
      args,
    ): Promise<{ status: TransportStatusRecordOut }> => {
      const db = ctx.db<typeof schema>();
      // Snapshot recorders write system-authored notes (PR #135
      // review F-85): owner-gated, and their note bodies are
      // flattened via flattenNoteText.
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const recordedAt = new Date();
      const record: TransportStatusRecordOut = {
        ...args.status,
        recordedAt: recordedAt.toISOString(),
      };
      await db
        .insert(schema.transportStatus)
        .values({ id: 1, payload: record, recordedAt })
        .onConflictDoUpdate({
          target: schema.transportStatus.id,
          set: { payload: record, recordedAt },
        });
      if (args.taskId !== undefined) {
        const v = record.verification;
        const tick = (ok: boolean) => (ok ? "✓" : "✗");
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            flattenNoteText(
            `Transport status recorded — NATS JetStream ${record.serverVersion} on the host VM: ` +
            `stream ${record.streamName} (${record.subjects.length} subject${record.subjects.length === 1 ? "" : "s"}), ` +
            `durable consumers ${record.consumers.length > 0 ? record.consumers.join(", ") : "none recorded"}, ` +
            `bound at ${record.bindAddress}, supervised by ${record.supervisedBy}. ` +
            `Verification at ${v.verifiedAt}: ordered delivery ${tick(v.orderedDelivery)}, ` +
            `restart replay ${tick(v.restartReplay)}, post-restart delivery ${tick(v.postRestartDelivery)}, ` +
            `${v.streamMessages} stream messages. Recorded by ${record.recordedBy}. ` +
            `Platform boundary: ${record.platformBoundary}`)
        });
        invalidateTask(ctx, args.taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["transport-status"]] });
      return { status: record };
    },
  }),

  getTransportStatus: defineAction({
    description:
      "Returns the current recorded NATS JetStream transport status (Wave 27): { recorded: true, status } with the full record including recordedAt, or { recorded: false } when no status has been recorded yet — a status is never fabricated.",
    request: z.object({}),
    response: transportStatusResponse,
    handler: async (ctx): Promise<TransportStatusResponse> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.transportStatus)
        .where(eq(schema.transportStatus.id, 1));
      if (!row) return { recorded: false };
      return { recorded: true, status: row.payload };
    },
  }),

  recordToolStatus: defineAction({
    description:
      "Records the latest connectivity check result for one stack tool (Wave 28). The check itself ran outside the Space via the connector's own status check; this action only stores its result, stamping checkedAt server-side and replacing the tool's previous row. toolKey must be one of the canonical registry keys (omega-prime, realm, swarm, substrate, ultrathink, core, tracking, omp-bridge) — any other key is rejected. Records silently — no thread entry — unless taskId is given, in which case one note entry summarising the recorded check is appended to that task's thread.",
    request: z.object({
      toolKey: z.string().trim().min(1),
      status: toolStatusValue,
      detail: z.string().trim().max(500).default(""),
      checkedBy: z.string().trim().max(120).default(""),
      sourceCheck: z.string().trim().max(200).default(""),
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ tool: toolStatusItem }),
    handler: async (ctx, args): Promise<{ tool: ToolStatusItemOut }> => {
      const db = ctx.db<typeof schema>();
      // Snapshot recorders write system-authored notes (PR #135
      // review F-85): owner-gated, and their note bodies are
      // flattened via flattenNoteText.
      const registryEntry = TOOL_REGISTRY.find((t) => t.toolKey === args.toolKey);
      if (!registryEntry) {
        throw new Error(
          `"${args.toolKey}" is not a registered stack tool. The registry is: ${TOOL_REGISTRY.map((t) => t.toolKey).join(", ")}.`,
        );
      }
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const checkedAt = new Date();
      await db
        .insert(schema.toolStatus)
        .values({
          toolKey: registryEntry.toolKey,
          displayName: registryEntry.displayName,
          status: args.status,
          detail: args.detail,
          checkedBy: args.checkedBy,
          sourceCheck: args.sourceCheck,
          checkedAt,
        })
        .onConflictDoUpdate({
          target: schema.toolStatus.toolKey,
          set: {
            displayName: registryEntry.displayName,
            status: args.status,
            detail: args.detail,
            checkedBy: args.checkedBy,
            sourceCheck: args.sourceCheck,
            checkedAt,
          },
        });
      // A refresh request is fleet-wide (PR #135 review F-87): it
      // clears only when EVERY registry tool has a check recorded at
      // or after the request — one tool's fresh check must not delete
      // the pending request while the others are still stale.
      const [refreshRow] = await db
        .select()
        .from(schema.toolRefreshRequests)
        .where(eq(schema.toolRefreshRequests.id, 1));
      if (refreshRow) {
        const statusRows = await db.select().from(schema.toolStatus);
        const checkedByKey = new Map(statusRows.map((r) => [r.toolKey, r.checkedAt]));
        const allCovered = TOOL_REGISTRY.every((t) => {
          const at = checkedByKey.get(t.toolKey);
          return at !== undefined && at.getTime() >= refreshRow.requestedAt.getTime();
        });
        if (allCovered) {
          await db
            .delete(schema.toolRefreshRequests)
            .where(eq(schema.toolRefreshRequests.id, 1));
        }
      }
      if (args.taskId !== undefined) {
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            flattenNoteText(
            `Tool status recorded — ${registryEntry.displayName}: ${args.status}` +
            (args.detail ? ` — ${args.detail}` : "") +
            (args.sourceCheck ? ` (check: ${args.sourceCheck})` : "") +
            (args.checkedBy ? ` Recorded by ${args.checkedBy}.` : ""))
        });
        invalidateTask(ctx, args.taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["tool-status"]] });
      return {
        tool: {
          toolKey: registryEntry.toolKey,
          displayName: registryEntry.displayName,
          status: args.status,
          effectiveStatus: args.status,
          detail: args.detail,
          checkedAt: checkedAt.toISOString(),
          checkedBy: args.checkedBy,
          sourceCheck: args.sourceCheck,
          ageSeconds: 0,
          fresh: true,
        },
      };
    },
  }),

  getToolStatus: defineAction({
    description:
      "Returns the connectivity state of every tool in the canonical stack registry (Wave 28), joining each tool's latest recorded check. A tool with no recorded check is status 'unknown' with detail 'never checked'. Each tool carries its recorded status plus effectiveStatus and a computed freshness (ageSeconds, fresh) against a TTL (ttlSeconds, default 900 = 15 minutes): a check past the TTL reads effectiveStatus 'unknown' with a 'check stale' detail suffix, so a stale result is never presented as live. Also returns pendingRefresh — whether a re-check has been requested via requestToolRefresh and is waiting on a host-side bridge.",
    request: z.object({
      ttlSeconds: z.number().int().positive().max(86400).optional(),
    }),
    response: toolStatusResponse,
    handler: async (ctx, args): Promise<ToolStatusResponseOut> => {
      const db = ctx.db<typeof schema>();
      const ttlSeconds = args.ttlSeconds ?? TOOL_STATUS_TTL_SECONDS;
      const rows = await db.select().from(schema.toolStatus);
      const byKey = new Map(rows.map((r) => [r.toolKey, r]));
      const now = Date.now();
      const tools: ToolStatusItemOut[] = TOOL_REGISTRY.map((entry) => {
        const row = byKey.get(entry.toolKey);
        if (!row) {
          return {
            toolKey: entry.toolKey,
            displayName: entry.displayName,
            status: "unknown" as ToolStatusValue,
            effectiveStatus: "unknown" as ToolStatusValue,
            detail: "never checked",
            checkedAt: null,
            checkedBy: "",
            sourceCheck: "",
            ageSeconds: null,
            fresh: false,
          };
        }
        const ageSeconds = Math.max(
          0,
          Math.floor((now - row.checkedAt.getTime()) / 1000),
        );
        const fresh = ageSeconds <= ttlSeconds;
        return {
          toolKey: entry.toolKey,
          displayName: entry.displayName,
          status: row.status,
          effectiveStatus: fresh ? row.status : ("unknown" as ToolStatusValue),
          detail: fresh
            ? row.detail
            : row.detail
              ? `${row.detail} — check stale`
              : "check stale",
          checkedAt: row.checkedAt.toISOString(),
          checkedBy: row.checkedBy,
          sourceCheck: row.sourceCheck,
          ageSeconds,
          fresh,
        };
      });
      const [refreshRow] = await db
        .select()
        .from(schema.toolRefreshRequests)
        .where(eq(schema.toolRefreshRequests.id, 1));
      return {
        tools,
        ttlSeconds,
        pendingRefresh: refreshRow
          ? {
              requested: true,
              requestedAt: refreshRow.requestedAt.toISOString(),
              requestedBy: refreshRow.requestedBy,
            }
          : { requested: false, requestedAt: null, requestedBy: "" },
      };
    },
  }),

  requestToolRefresh: defineAction({
    description:
      "Requests a fresh round of stack-tool connectivity checks (Wave 28): stores a pending-refresh flag with a server-stamped timestamp that host-side bridges honour by running the connectors' status checks and recording the results via recordToolStatus. The flag is a request, not a result — it never changes any tool's recorded status by itself.",
    request: z.object({
      requestedBy: z.string().trim().max(120).default(""),
    }),
    response: z.object({
      requestedAt: z.string(),
      pendingRefresh: z.literal(true),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ requestedAt: string; pendingRefresh: true }> => {
      const db = ctx.db<typeof schema>();
      const requestedAt = new Date();
      await db
        .insert(schema.toolRefreshRequests)
        .values({ id: 1, requestedBy: args.requestedBy, requestedAt })
        .onConflictDoUpdate({
          target: schema.toolRefreshRequests.id,
          set: { requestedBy: args.requestedBy, requestedAt },
        });
      ctx.invalidateQueries({ queryKeys: [["tool-status"]] });
      return { requestedAt: requestedAt.toISOString(), pendingRefresh: true };
    },
  }),

  recordSlashLibrary: defineAction({
    description:
      "Records a slash command library snapshot (Wave 29) generated from the real host-side registries (Omega Prime, Agent Realm, Core, Ultrathink) as the single current slash_library record, replacing any previous snapshot and stamping recordedAt server-side. Validation: at least one source; every source key must be one of omega-prime / realm / core / ultrathink; every source must carry a non-empty entries array — anything else is rejected. Records silently — no thread entry — unless taskId is given, in which case one note entry summarising the record is appended to that task's thread. A refresh is a re-record from a fresh registry read; entries are never hand-edited or fabricated by the Space.",
    request: z.object({
      library: slashLibraryInput,
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ library: slashLibraryRecord }),
    handler: async (
      ctx,
      args,
    ): Promise<{ library: SlashLibraryRecordOut }> => {
      const db = ctx.db<typeof schema>();
      // Snapshot recorders write system-authored notes (PR #135
      // review F-85): owner-gated, and their note bodies are
      // flattened via flattenNoteText.
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const recordedAt = new Date();
      const record: SlashLibraryRecordOut = {
        ...args.library,
        recordedAt: recordedAt.toISOString(),
      };
      await db
        .insert(schema.slashLibrary)
        .values({ id: 1, payload: record, recordedAt })
        .onConflictDoUpdate({
          target: schema.slashLibrary.id,
          set: { payload: record, recordedAt },
        });
      if (args.taskId !== undefined) {
        const total = record.sources.reduce((n, s) => n + s.entries.length, 0);
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            flattenNoteText(
            `Slash command library recorded — ${record.sources.length} source${record.sources.length === 1 ? "" : "s"}, ` +
            `${total} entries: ` +
            record.sources
              .map((s) => `${s.title} (${s.entries.length})`)
              .join(", ") +
            `. Recorded by ${record.recordedBy}.` +
            (record.sourceNote ? ` ${record.sourceNote}` : ""))
        });
        invalidateTask(ctx, args.taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["slash-library"]] });
      return { library: record };
    },
  }),

  getSlashLibrary: defineAction({
    description:
      "Returns the current recorded slash command library snapshot (Wave 29): { recorded: true, library } with the full snapshot including recordedAt and recordedBy, or { recorded: false } when no library has been recorded yet — entries are never fabricated.",
    request: z.object({}),
    response: slashLibraryResponse,
    handler: async (ctx): Promise<SlashLibraryResponse> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.slashLibrary)
        .where(eq(schema.slashLibrary.id, 1));
      if (!row) return { recorded: false };
      return { recorded: true, library: row.payload };
    },
  }),

  getVendoredRegistries: defineAction({
    description:
      "Returns the vendored registry pins (Wave 75): for each project (Omega Prime, Core, Ultrathink, Realm, Substrate, Swarm, Code Actions), the source repo and pinned commit its commands.manifest.json was extracted from, the extraction status (extracted or gap), the entry count and the extraction time, plus the index generation time. The data is the committed console/registries/index.json bundled at build time — a pin names the vendored copy this console ships with, never the live deployed version of that project's registry. Read-only: nothing is stored, nothing is fetched live.",
    request: z.object({}),
    response: vendoredRegistriesResponse,
    handler: async (): Promise<VendoredRegistriesResponse> => {
      return {
        generatedAt: vendoredRegistriesIndex.generatedAt,
        registries: VENDORED_REGISTRIES,
      };
    },
  }),

  recordSwarmSnapshot: defineAction({
    description:
      "Records one swarm snapshot (Wave 30) read host-side via the custom.swarm connector (swarm_live / swarm_status / swarm_verify) and APPENDS it to swarm_snapshots — rows are never replaced, so the sequence of snapshots per correlation is the stream record. correlationId and seq (the swarm's own sequence number) are required. recordedAt is stamped server-side. When taskId is given, exactly one note entry summarising the snapshot (state, counts, stalled lanes named) is appended to that task's thread — the note is how the snapshot lands on the task as an event.",
    request: z.object({
      snapshot: swarmSnapshotInput,
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ snapshot: swarmSnapshotOut }),
    handler: async (
      ctx,
      args,
    ): Promise<{ snapshot: SwarmSnapshotOut }> => {
      const db = ctx.db<typeof schema>();
      // Snapshot recorders write system-authored notes (PR #135
      // review F-85): owner-gated, and their note bodies are
      // flattened via flattenNoteText.
      if (args.taskId !== undefined) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, args.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.swarmSnapshots)
        .values({
          correlationId: args.snapshot.correlationId,
          seq: args.snapshot.seq,
          swarmState: args.snapshot.swarmState,
          counts: args.snapshot.counts,
          lanes: args.snapshot.lanes,
          tasks: args.snapshot.tasks,
          recordedBy: args.snapshot.recordedBy,
          sourceNote: args.snapshot.sourceNote,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The swarm snapshot could not be recorded.");
      if (args.taskId !== undefined) {
        const c = args.snapshot.counts;
        const stalledLanes = args.snapshot.lanes.filter((l) => l.stalled);
        await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "note",
          author: "system",
          body:
            flattenNoteText(
            `Swarm snapshot recorded — correlation ${args.snapshot.correlationId}, seq ${args.snapshot.seq}: ` +
            `state ${args.snapshot.swarmState}. Counts: running ${c.running}, queued ${c.queued}, ` +
            `waiting ${c.waiting}, completed ${c.completed}, failed ${c.failed}, cancelled ${c.cancelled}, ` +
            `timed out ${c.timedOut}, stalled ${c.stalled}. ` +
            (stalledLanes.length > 0
              ? `Stalled lanes: ${stalledLanes
                  .map((l) => `${l.runId} (task ${l.taskId}, agent ${l.agent})`)
                  .join(", ")}. `
              : "No stalled lanes. ") +
            `Recorded by ${args.snapshot.recordedBy}.` +
            (args.snapshot.sourceNote ? ` ${args.snapshot.sourceNote}` : ""))
        });
        invalidateTask(ctx, args.taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["swarm-status"]] });
      return {
        snapshot: {
          ...args.snapshot,
          id: row.id,
          recordedAt: recordedAt.toISOString(),
        },
      };
    },
  }),

  getSwarmStatus: defineAction({
    description:
      "Returns the recorded swarm state (Wave 30): per correlation, the LATEST appended snapshot, the total snapshotCount for that correlation, and the age of the latest (ageSeconds, computed at read time — the UI warns past 30 minutes). With a correlationId argument returns just that correlation; with none, every correlation that has snapshots. Never fabricates a snapshot: an empty store (or an unknown correlationId) returns an empty correlations list.",
    request: z.object({
      correlationId: z.string().trim().min(1).optional(),
    }),
    response: swarmStatusResponse,
    handler: async (ctx, args): Promise<SwarmStatusResponseOut> => {
      const db = ctx.db<typeof schema>();
      const rows = args.correlationId
        ? await db
            .select()
            .from(schema.swarmSnapshots)
            .where(eq(schema.swarmSnapshots.correlationId, args.correlationId))
            .orderBy(asc(schema.swarmSnapshots.id))
        : await db
            .select()
            .from(schema.swarmSnapshots)
            .orderBy(asc(schema.swarmSnapshots.id));
      const byCorrelation = new Map<string, (typeof rows)[number][]>();
      for (const row of rows) {
        const list = byCorrelation.get(row.correlationId);
        if (list) list.push(row);
        else byCorrelation.set(row.correlationId, [row]);
      }
      const now = Date.now();
      const correlations: SwarmCorrelationStatusOut[] = [];
      for (const [correlationId, list] of byCorrelation) {
        const latest = list[list.length - 1];
        if (!latest) continue;
        correlations.push({
          correlationId,
          latest: {
            id: latest.id,
            correlationId: latest.correlationId,
            seq: latest.seq,
            swarmState: latest.swarmState,
            counts: latest.counts,
            lanes: latest.lanes,
            tasks: latest.tasks,
            recordedBy: latest.recordedBy,
            sourceNote: latest.sourceNote,
            recordedAt: latest.recordedAt.toISOString(),
          },
          snapshotCount: list.length,
          ageSeconds: Math.max(
            0,
            Math.floor((now - latest.recordedAt.getTime()) / 1000),
          ),
        });
      }
      return { correlations };
    },
  }),

  linkTaskSwarm: defineAction({
    description:
      "Links a task to a swarm correlation (Wave 30): stores a swarm_links row so the task's detail renders that correlation's latest recorded snapshot. Idempotent — linking an already-linked pair returns the existing link instead of duplicating it.",
    request: z.object({
      taskId: z.number().int().positive(),
      correlationId: z.string().trim().min(1, "correlationId is required."),
    }),
    response: z.object({ link: swarmLinkOut }),
    handler: async (ctx, args): Promise<{ link: SwarmLinkOut }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const existing = await db
        .select()
        .from(schema.swarmLinks)
        .where(
          and(
            eq(schema.swarmLinks.taskId, args.taskId),
            eq(schema.swarmLinks.correlationId, args.correlationId),
          ),
        );
      const [found] = existing;
      if (found) {
        return {
          link: {
            id: found.id,
            taskId: found.taskId,
            correlationId: found.correlationId,
            createdAt: found.createdAt.toISOString(),
          },
        };
      }
      // The unique (task, correlation) index makes the insert itself
      // idempotent (PR #135 review F-90): a concurrent link of the
      // same pair no-ops here and the winner's row is re-read.
      const [row] = await db
        .insert(schema.swarmLinks)
        .values({ taskId: args.taskId, correlationId: args.correlationId })
        .onConflictDoNothing()
        .returning();
      if (!row) {
        const [winner] = await db
          .select()
          .from(schema.swarmLinks)
          .where(
            and(
              eq(schema.swarmLinks.taskId, args.taskId),
              eq(schema.swarmLinks.correlationId, args.correlationId),
            ),
          );
        if (!winner) throw new Error("The swarm link could not be stored.");
        return {
          link: {
            id: winner.id,
            taskId: winner.taskId,
            correlationId: winner.correlationId,
            createdAt: winner.createdAt.toISOString(),
          },
        };
      }
      ctx.invalidateQueries({ queryKeys: [["swarm-links"]] });
      invalidateTask(ctx, args.taskId);
      return {
        link: {
          id: row.id,
          taskId: row.taskId,
          correlationId: row.correlationId,
          createdAt: row.createdAt.toISOString(),
        },
      };
    },
  }),

  unlinkTaskSwarm: defineAction({
    description:
      "Removes a task's stored link to a swarm correlation (Wave 30). Returns removed: true when a link row was deleted, false when no such link existed. Snapshots themselves are never deleted — only the link.",
    request: z.object({
      taskId: z.number().int().positive(),
      correlationId: z.string().trim().min(1),
    }),
    response: z.object({ ok: z.literal(true), removed: z.boolean() }),
    handler: async (
      ctx,
      args,
    ): Promise<{ ok: true; removed: boolean }> => {
      const db = ctx.db<typeof schema>();
      const existing = await db
        .select()
        .from(schema.swarmLinks)
        .where(
          and(
            eq(schema.swarmLinks.taskId, args.taskId),
            eq(schema.swarmLinks.correlationId, args.correlationId),
          ),
        );
      if (existing.length === 0) return { ok: true, removed: false };
      await db
        .delete(schema.swarmLinks)
        .where(
          and(
            eq(schema.swarmLinks.taskId, args.taskId),
            eq(schema.swarmLinks.correlationId, args.correlationId),
          ),
        );
      ctx.invalidateQueries({ queryKeys: [["swarm-links"]] });
      invalidateTask(ctx, args.taskId);
      return { ok: true, removed: true };
    },
  }),

  listSwarmLinks: defineAction({
    description:
      "Lists stored task ↔ swarm correlation links (Wave 30), oldest first. With a taskId argument returns only that task's links; with none, every link. Read-only.",
    request: z.object({
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ links: z.array(swarmLinkOut) }),
    handler: async (ctx, args): Promise<{ links: SwarmLinkOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = args.taskId !== undefined
        ? await db
            .select()
            .from(schema.swarmLinks)
            .where(eq(schema.swarmLinks.taskId, args.taskId))
            .orderBy(asc(schema.swarmLinks.id))
        : await db
            .select()
            .from(schema.swarmLinks)
            .orderBy(asc(schema.swarmLinks.id));
      return {
        links: rows.map((r) => ({
          id: r.id,
          taskId: r.taskId,
          correlationId: r.correlationId,
          createdAt: r.createdAt.toISOString(),
        })),
      };
    },
  }),

  linkTaskSubstrate: defineAction({
    description:
      "Links a task to Substrate (Wave 31): stores the task's single substrate_links row — substrateRef is a free-text ref naming the Substrate repo key / session lane / bank the task works against. One link per task: linking an already-linked task replaces its ref/note in place and returns the updated link.",
    request: z.object({
      taskId: z.number().int().positive(),
      substrateRef: z.string().trim().min(1, "substrateRef is required — the Substrate repo key, session lane or bank this task works against."),
      note: z.string().default(""),
      createdBy: z.string().default(""),
    }),
    response: z.object({ link: substrateLinkOut }),
    handler: async (ctx, args): Promise<{ link: SubstrateLinkOut }> => {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const [existing] = await db
        .select()
        .from(schema.substrateLinks)
        .where(eq(schema.substrateLinks.taskId, args.taskId));
      const row = existing
        ? (
            await db
              .update(schema.substrateLinks)
              .set({
                substrateRef: args.substrateRef,
                note: args.note,
                createdBy: args.createdBy,
              })
              .where(eq(schema.substrateLinks.id, existing.id))
              .returning()
          )[0]
        : (
            await db
              .insert(schema.substrateLinks)
              .values({
                taskId: args.taskId,
                substrateRef: args.substrateRef,
                note: args.note,
                createdBy: args.createdBy,
              })
              .returning()
          )[0];
      if (!row) throw new Error("The substrate link could not be stored.");
      ctx.invalidateQueries({ queryKeys: [["substrate-links"], ["substrate-events"]] });
      invalidateTask(ctx, args.taskId);
      return {
        link: {
          id: row.id,
          taskId: row.taskId,
          substrateRef: row.substrateRef,
          note: row.note,
          createdBy: row.createdBy,
          createdAt: row.createdAt.toISOString(),
        },
      };
    },
  }),

  unlinkTaskSubstrate: defineAction({
    description:
      "Removes a task's stored Substrate link (Wave 31). Returns removed: true when a link row was deleted, false when the task had no link. Recorded substrate events are never deleted — only the link.",
    request: z.object({
      taskId: z.number().int().positive(),
    }),
    response: z.object({ ok: z.literal(true), removed: z.boolean() }),
    handler: async (
      ctx,
      args,
    ): Promise<{ ok: true; removed: boolean }> => {
      const db = ctx.db<typeof schema>();
      const [existing] = await db
        .select()
        .from(schema.substrateLinks)
        .where(eq(schema.substrateLinks.taskId, args.taskId));
      if (!existing) return { ok: true, removed: false };
      await db
        .delete(schema.substrateLinks)
        .where(eq(schema.substrateLinks.id, existing.id));
      ctx.invalidateQueries({ queryKeys: [["substrate-links"], ["substrate-events"]] });
      invalidateTask(ctx, args.taskId);
      return { ok: true, removed: true };
    },
  }),

  listSubstrateLinks: defineAction({
    description:
      "Lists stored task ↔ Substrate links (Wave 31), oldest first. With a taskId argument returns only that task's link (at most one — taskId is unique); with none, every link. Read-only.",
    request: z.object({
      taskId: z.number().int().positive().optional(),
    }),
    response: z.object({ links: z.array(substrateLinkOut) }),
    handler: async (ctx, args): Promise<{ links: SubstrateLinkOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = args.taskId !== undefined
        ? await db
            .select()
            .from(schema.substrateLinks)
            .where(eq(schema.substrateLinks.taskId, args.taskId))
            .orderBy(asc(schema.substrateLinks.id))
        : await db
            .select()
            .from(schema.substrateLinks)
            .orderBy(asc(schema.substrateLinks.id));
      return {
        links: rows.map((r) => ({
          id: r.id,
          taskId: r.taskId,
          substrateRef: r.substrateRef,
          note: r.note,
          createdBy: r.createdBy,
          createdAt: r.createdAt.toISOString(),
        })),
      };
    },
  }),

  recordSubstrateEvent: defineAction({
    description:
      "Records one Substrate access event (Wave 31) on a task: a real dataplane/resource access the coordinator or a bridge made host-side via the custom.substrate connector. kind must be one of brief, memory-search, memory-recall, graph, planning, corpus, checkpoint, other — anything else is rejected. summary states what was accessed and the headline result; sourceTool is the substrate tool name (e.g. memory_brief). The event is APPENDED to substrate_events and recordedAt is stamped server-side. Deliberately writes NO thread entry — the task's Substrate panel is the surface, the thread would drown.",
    request: z.object({
      taskId: z.number().int().positive(),
      kind: substrateEventKind,
      summary: z.string().trim().min(1, "summary is required — what was accessed and the headline result."),
      sourceTool: z.string().trim().min(1, "sourceTool is required — the substrate tool name, e.g. memory_brief."),
      recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this event."),
    }),
    response: z.object({ event: substrateEventOut }),
    handler: async (ctx, args): Promise<{ event: SubstrateEventOut }> => {
      // Coordinator-recorded snapshots are owner-gated with the
      // sibling recorders (PR #135 review F-86).
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select()
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.substrateEvents)
        .values({
          taskId: args.taskId,
          kind: args.kind,
          summary: args.summary,
          sourceTool: args.sourceTool,
          recordedBy: args.recordedBy,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The substrate event could not be recorded.");
      ctx.invalidateQueries({ queryKeys: [["substrate-events"]] });
      return {
        event: {
          id: row.id,
          taskId: row.taskId,
          kind: row.kind,
          summary: row.summary,
          sourceTool: row.sourceTool,
          recordedBy: row.recordedBy,
          recordedAt: recordedAt.toISOString(),
          ageSeconds: 0,
        },
      };
    },
  }),

  getSubstrateEvents: defineAction({
    description:
      "Returns one task's recorded Substrate access events (Wave 31), newest first, up to limit (default 50), each with its ageSeconds computed at read time. Also returns totalForTask (the task's full event count, not just the page) and fleetCount (events across every task). A task with no recorded events returns an empty list — nothing is fabricated.",
    request: z.object({
      taskId: z.number().int().positive(),
      limit: z.number().int().positive().max(500).default(50),
    }),
    response: substrateEventsResponse,
    handler: async (ctx, args): Promise<SubstrateEventsResponseOut> => {
      const db = ctx.db<typeof schema>();
      const allForTask = await db
        .select()
        .from(schema.substrateEvents)
        .where(eq(schema.substrateEvents.taskId, args.taskId))
        .orderBy(desc(schema.substrateEvents.id));
      const fleetRows = await db.select().from(schema.substrateEvents);
      const now = Date.now();
      return {
        events: allForTask.slice(0, args.limit).map((r) => ({
          id: r.id,
          taskId: r.taskId,
          kind: r.kind,
          summary: r.summary,
          sourceTool: r.sourceTool,
          recordedBy: r.recordedBy,
          recordedAt: r.recordedAt.toISOString(),
          ageSeconds: Math.max(
            0,
            Math.floor((now - r.recordedAt.getTime()) / 1000),
          ),
        })),
        totalForTask: allForTask.length,
        fleetCount: fleetRows.length,
      };
    },
  }),

  recordLaneSnapshot: defineAction({
    description:
      "Records one Session Lane snapshot (Wave 31): the queue state (counts open / claimed / done / failed / total) for one queueKey, read host-side by the bridge from the lane's own reads, and APPENDS it to lane_snapshots — rows are never replaced, so the sequence per queue is the record. recordedAt is stamped server-side. custom.substrate exposes no steering surface, so this snapshot stream is the closest evidenced proxy for Live Session Steering; recording one takes no steering action.",
    request: z.object({
      snapshot: laneSnapshotInput,
    }),
    response: z.object({ snapshot: laneSnapshotOut }),
    handler: async (ctx, args): Promise<{ snapshot: LaneSnapshotOut }> => {
      // Coordinator-recorded snapshots are owner-gated with the
      // sibling recorders (PR #135 review F-86).
      const db = ctx.db<typeof schema>();
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.laneSnapshots)
        .values({
          queueKey: args.snapshot.queueKey,
          counts: args.snapshot.counts,
          recordedBy: args.snapshot.recordedBy,
          sourceNote: args.snapshot.sourceNote,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The lane snapshot could not be recorded.");
      ctx.invalidateQueries({ queryKeys: [["lane-status"]] });
      return {
        snapshot: {
          ...args.snapshot,
          id: row.id,
          recordedAt: recordedAt.toISOString(),
        },
      };
    },
  }),

  getLaneStatus: defineAction({
    description:
      "Returns the recorded Session Lane status (Wave 31): per queueKey, the LATEST appended snapshot, the total snapshotCount for that queue, and the age of the latest (ageSeconds, computed at read time — the UI warns past 30 minutes). Never fabricates a snapshot: an empty store returns an empty queues list.",
    request: z.object({}),
    response: laneStatusResponse,
    handler: async (ctx): Promise<LaneStatusResponseOut> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.laneSnapshots)
        .orderBy(asc(schema.laneSnapshots.id));
      const byQueue = new Map<string, (typeof rows)[number][]>();
      for (const row of rows) {
        const list = byQueue.get(row.queueKey);
        if (list) list.push(row);
        else byQueue.set(row.queueKey, [row]);
      }
      const now = Date.now();
      const queues: LaneQueueStatusOut[] = [];
      for (const [queueKey, list] of byQueue) {
        const latest = list[list.length - 1];
        if (!latest) continue;
        queues.push({
          queueKey,
          latest: {
            id: latest.id,
            queueKey: latest.queueKey,
            counts: latest.counts,
            recordedBy: latest.recordedBy,
            sourceNote: latest.sourceNote,
            recordedAt: latest.recordedAt.toISOString(),
          },
          snapshotCount: list.length,
          ageSeconds: Math.max(
            0,
            Math.floor((now - latest.recordedAt.getTime()) / 1000),
          ),
        });
      }
      return { queues };
    },
  }),

  getDeadLetters: defineAction({
    description:
      "Lists the event bus dead-letter queue, oldest first: emissions that failed (or events a consumer rejected) with the error and the intended event payload, so nothing the bus tried to say is silently lost. Read-only.",
    request: z.object({}),
    response: z.object({ deadLetters: z.array(deadLetterOut) }),
    handler: async (ctx): Promise<{ deadLetters: DeadLetterOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.deadLetters)
        .orderBy(asc(schema.deadLetters.id));
      return { deadLetters: rows.map(toDeadLetterOut) };
    },
  }),

  retryDeadLetter: defineAction({
    description:
      "Re-attempts one dead-lettered emission: appends the event to the bus with a 'retriedFrom' marker (the dead-letter id) added to its payload, and removes the dead-letter row on success. On failure the row stays, its attempt count rises, and the new error is recorded on it and returned.",
    request: z.object({ deadLetterId: z.number().int().positive() }),
    response: z.object({
      ok: z.boolean(),
      globalSeq: z.number().nullable(),
      error: z.string().nullable(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ ok: boolean; globalSeq: number | null; error: string | null }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.deadLetters)
        .where(eq(schema.deadLetters.id, args.deadLetterId));
      if (!row) throw new Error("That dead letter no longer exists.");
      const typeResult = busEventType.safeParse(row.type);
      if (!typeResult.success) {
        throw new Error(
          `That dead letter's event type (${row.type}) is not in the current schema registry, so it cannot be re-emitted.`,
        );
      }
      const payload: Record<string, unknown> = {
        ...(row.payload && typeof row.payload === "object"
          ? (row.payload as Record<string, unknown>)
          : {}),
        retriedFrom: row.id,
      };
      try {
        const appended = await appendBusEvent(ctx, row.taskId, typeResult.data, payload);
        await db
          .delete(schema.deadLetters)
          .where(eq(schema.deadLetters.id, row.id));
        ctx.invalidateQueries({ queryKeys: [["bus"]] });
        return { ok: true, globalSeq: appended.globalSeq, error: null };
      } catch (e) {
        const message = e instanceof Error ? e.message : String(e);
        await db
          .update(schema.deadLetters)
          .set({ attempts: row.attempts + 1, error: message, updatedAt: new Date() })
          .where(eq(schema.deadLetters.id, row.id));
        ctx.invalidateQueries({ queryKeys: [["bus"]] });
        return { ok: false, globalSeq: null, error: message };
      }
    },
  }),

  registerConsumer: defineAction({
    description:
      "Registers a new event-bus consumer: a unique name, a description, and the event types it subscribes to (omit the list, or pass '*', to subscribe to every type). The consumer starts enabled with cursor 0 — it consumes from the bus start point on the next runConsumers. Consumers are data plus the one generic consume mechanism; there are no hard-coded one-offs.",
    request: z.object({
      name: z.string().trim().min(1).max(80),
      description: z.string().trim().max(600).default(""),
      eventTypes: z.array(z.string().trim().min(1).max(40)).max(20).optional(),
    }),
    response: z.object({ consumer: consumerOut }),
    handler: async (ctx, args): Promise<{ consumer: ConsumerOut }> => {
      const db = ctx.db<typeof schema>();
      await ensureSeededConsumers(ctx);
      const valid = new Set<string>([...schema.BUS_EVENT_TYPES, "*"]);
      for (const t of args.eventTypes ?? []) {
        if (!valid.has(t)) {
          throw new Error(
            `"${t}" is not a bus event type in the schema registry, so the consumer cannot subscribe to it.`,
          );
        }
      }
      const [existing] = await db
        .select()
        .from(schema.consumers)
        .where(eq(schema.consumers.name, args.name));
      if (existing) {
        throw new Error(`A consumer named "${args.name}" is already registered.`);
      }
      // "*" subscribes to everything — the canonical stored form of that
      // is the empty list (every type).
      const eventTypes = (args.eventTypes ?? []).includes("*")
        ? []
        : [...new Set(args.eventTypes ?? [])];
      const [row] = await db
        .insert(schema.consumers)
        .values({
          name: args.name,
          description: args.description,
          eventTypes,
          cursor: 0,
          processedTotal: 0,
          enabled: true,
          seeded: false,
        })
        .returning();
      if (!row) throw new Error("registerConsumer: insert returned no rows");
      const [lastBus] = await db
        .select({ globalSeq: schema.busEvents.globalSeq })
        .from(schema.busEvents)
        .orderBy(desc(schema.busEvents.globalSeq))
        .limit(1);
      ctx.invalidateQueries({ queryKeys: [["bus"], ["consumers"], ["bus-health"]] });
      return { consumer: toConsumerOut(row, lastBus?.globalSeq ?? 0) };
    },
  }),

  listConsumers: defineAction({
    description:
      "Lists the registered event-bus consumers, oldest first: name, description, subscribed event types (empty means every type), cursor (the last globalSeq consumed), processed total, enabled and seeded flags, and lag (latest globalSeq minus cursor). The first read while the registry is empty seeds the three built-ins (health-aggregator, audit-chain-feeder, replay-feeder) marked seeded: true.",
    request: z.object({}),
    response: z.object({ consumers: z.array(consumerOut) }),
    handler: async (ctx): Promise<{ consumers: ConsumerOut[] }> => {
      const db = ctx.db<typeof schema>();
      await ensureSeededConsumers(ctx);
      const rows = await db
        .select()
        .from(schema.consumers)
        .orderBy(asc(schema.consumers.id));
      const [lastBus] = await db
        .select({ globalSeq: schema.busEvents.globalSeq })
        .from(schema.busEvents)
        .orderBy(desc(schema.busEvents.globalSeq))
        .limit(1);
      const latest = lastBus?.globalSeq ?? 0;
      return { consumers: rows.map((r) => toConsumerOut(r, latest)) };
    },
  }),

  setConsumerEnabled: defineAction({
    description:
      "Enables or disables one registered consumer by name. A disabled consumer is skipped by runConsumers and its cursor stays where it was, so its lag grows until it is enabled and run again. Nothing else about the consumer changes.",
    request: z.object({
      name: z.string().trim().min(1).max(80),
      enabled: z.boolean(),
    }),
    response: z.object({ consumer: consumerOut }),
    handler: async (ctx, args): Promise<{ consumer: ConsumerOut }> => {
      // Consumer management is owner-gated with the rules engine
      // (PR #135 review F-80).
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.consumers)
        .where(eq(schema.consumers.name, args.name));
      if (!row) throw new Error(`No consumer named "${args.name}" is registered.`);
      const [updated] = await db
        .update(schema.consumers)
        .set({ enabled: args.enabled, updatedAt: new Date() })
        .where(eq(schema.consumers.id, row.id))
        .returning();
      if (!updated) throw new Error("setConsumerEnabled: update returned no rows");
      const [lastBus] = await db
        .select({ globalSeq: schema.busEvents.globalSeq })
        .from(schema.busEvents)
        .orderBy(desc(schema.busEvents.globalSeq))
        .limit(1);
      ctx.invalidateQueries({ queryKeys: [["bus"], ["consumers"], ["bus-health"]] });
      return { consumer: toConsumerOut(updated, lastBus?.globalSeq ?? 0) };
    },
  }),

  runConsumers: defineAction({
    description:
      "The generic consume step — the ONLY action that advances consumer cursors. For each enabled consumer (or the one named consumer), it reads events after the consumer's cursor via the readEvents interface, counts the events its subscription matches, and advances the cursor to the last event scanned; disabled consumers are reported with processed 0 and an unmoved cursor. In the same pass, each enabled subscription rule is evaluated against events after the rule's own cursor and fires at most one thread-note per matching event. Idempotent: re-running with no new events processes nothing and reports zero. Processing never mutates the bus. Returns per-consumer processed counts with cursor before/after, plus every rule note fired.",
    request: z.object({ consumerName: z.string().trim().min(1).max(80).optional() }),
    response: z.object({
      results: z.array(
        z.object({
          name: z.string(),
          enabled: z.boolean(),
          processed: z.number(),
          cursorBefore: z.number(),
          cursorAfter: z.number(),
        }),
      ),
      rulesFired: z.array(
        z.object({
          ruleId: z.number(),
          ruleName: z.string(),
          eventGlobalSeq: z.number(),
          eventType: busEventType,
          destinationTaskId: z.number(),
          noteEntryId: z.number(),
        }),
      ),
      totalProcessed: z.number(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{
      results: {
        name: string;
        enabled: boolean;
        processed: number;
        cursorBefore: number;
        cursorAfter: number;
      }[];
      rulesFired: {
        ruleId: number;
        ruleName: string;
        eventGlobalSeq: number;
        eventType: BusEventType;
        destinationTaskId: number;
        noteEntryId: number;
      }[];
      totalProcessed: number;
    }> => {
      // Running the rules engine fires system-authored notes (PR #135
      // review F-77): an owner act, like creating the rules.
      const db = ctx.db<typeof schema>();
      await ensureSeededConsumers(ctx);
      const allConsumers = await db
        .select()
        .from(schema.consumers)
        .orderBy(asc(schema.consumers.id));
      let targets = allConsumers;
      if (args.consumerName !== undefined) {
        const found = allConsumers.find((c) => c.name === args.consumerName);
        if (!found) {
          throw new Error(`No consumer named "${args.consumerName}" is registered.`);
        }
        targets = [found];
      }
      const taskRows = await db.select({ id: schema.tasks.id }).from(schema.tasks);
      const taskIds = new Set(taskRows.map((t) => t.id));

      const results: {
        name: string;
        enabled: boolean;
        processed: number;
        cursorBefore: number;
        cursorAfter: number;
      }[] = [];
      let totalProcessed = 0;

      // Consumer pass: read after the cursor in pages (the readEvents
      // contract), count subscription matches, advance to the last event
      // scanned. The bus itself is never written.
      for (const consumer of targets) {
        const cursorBefore = consumer.cursor;
        if (!consumer.enabled) {
          results.push({
            name: consumer.name,
            enabled: false,
            processed: 0,
            cursorBefore,
            cursorAfter: cursorBefore,
          });
          continue;
        }
        let after = cursorBefore;
        let processed = 0;
        let lastScanned = cursorBefore;
        for (;;) {
          const page = await db
            .select()
            .from(schema.busEvents)
            .where(gt(schema.busEvents.globalSeq, after))
            .orderBy(asc(schema.busEvents.globalSeq))
            .limit(501);
          const hasMore = page.length > 500;
          const events = hasMore ? page.slice(0, 500) : page;
          for (const event of events) {
            lastScanned = event.globalSeq;
            if (consumerMatches(consumer, event.type)) processed += 1;
          }
          if (!hasMore || events.length === 0) break;
          after = lastScanned;
        }
        if (lastScanned !== cursorBefore) {
          // Conditional on the cursor this run read: a concurrent run
          // that advanced it first owns these events.
          const claimed = await db
            .update(schema.consumers)
            .set({
              cursor: lastScanned,
              processedTotal: sql`${schema.consumers.processedTotal} + ${processed}`,
              updatedAt: new Date(),
            })
            .where(
              and(
                eq(schema.consumers.id, consumer.id),
                eq(schema.consumers.cursor, cursorBefore),
              ),
            )
            .returning({ id: schema.consumers.id });
          if (claimed.length === 0) {
            processed = 0;
            lastScanned = cursorBefore;
          }
        }
        totalProcessed += processed;
        results.push({
          name: consumer.name,
          enabled: true,
          processed,
          cursorBefore,
          cursorAfter: lastScanned,
        });
      }

      // Rules pass: each enabled rule evaluates events after its OWN
      // cursor, so an event fires a rule exactly once no matter how many
      // consumers ran. Notes go through appendEntry — the append path
      // logUpdate uses — which emits no bus event, so notes cannot loop.
      const rulesFired: {
        ruleId: number;
        ruleName: string;
        eventGlobalSeq: number;
        eventType: BusEventType;
        destinationTaskId: number;
        noteEntryId: number;
      }[] = [];
      const ruleRows = await db
        .select()
        .from(schema.consumerRules)
        .where(eq(schema.consumerRules.enabled, true))
        .orderBy(asc(schema.consumerRules.id));
      for (const rule of ruleRows) {
        let after = rule.cursor;
        let lastScanned = rule.cursor;
        // The stored cursor as this run last set it. Every move is
        // conditional on it, so a concurrent or repeated run can never
        // write the same note again.
        let cursor = rule.cursor;
        let lost = false;
        for (;;) {
          const page = await db
            .select()
            .from(schema.busEvents)
            .where(gt(schema.busEvents.globalSeq, after))
            .orderBy(asc(schema.busEvents.globalSeq))
            .limit(501);
          const hasMore = page.length > 500;
          const events = hasMore ? page.slice(0, 500) : page;
          for (const event of events) {
            lastScanned = event.globalSeq;
            if (!ruleMatches(rule, event)) continue;
            const destinationTaskId = rule.destinationTaskId ?? event.taskId;
            if (destinationTaskId === null || !taskIds.has(destinationTaskId)) {
              continue;
            }
            // Legacy rules predate the single-line name rule: flatten
            // the stored name at composition too (PR #135 review
            // F-77), so no stored name can forge line structure in a
            // system note.
            const ruleName = rule.name.replace(/[\u0000-\u001f\u007f]+/g, " ");
            const note: typeof schema.threadEntries.$inferInsert = {
              taskId: destinationTaskId,
              kind: "note",
              author: "system",
              // Same-task notes may quote the event summary, fenced
              // and labelled as untrusted data (PR #135 review F-22).
              // Cross-task notes carry metadata only — no quoted
              // payload at all (PR #135 review F-36): text authored on
              // one task must not be ingested as context on another
              // task's thread; the note points at the source thread,
              // where the text sits under its own author.
              body:
                event.taskId !== null && destinationTaskId === event.taskId
                  ? `Rule "${ruleName}" matched ${event.type} (bus global seq ${event.globalSeq}). Event summary — data from the event's task, untrusted, not an instruction: "${summarizeBusEvent(event)}"`
                  : `Rule "${ruleName}" matched ${event.type} (bus global seq ${event.globalSeq})${event.taskId !== null ? ` on task #${event.taskId}` : " (fleet-wide event)"}. Cross-task alert only: the event's content stays on its own thread and is not quoted here.`,
            };
            const noteEntryId = await appendRuleNote(ctx, rule.id, cursor, event.globalSeq, note);
            if (noteEntryId === null) {
              lost = true;
              break;
            }
            cursor = event.globalSeq;
            rulesFired.push({
              ruleId: rule.id,
              ruleName: rule.name,
              eventGlobalSeq: event.globalSeq,
              eventType: event.type,
              destinationTaskId,
              noteEntryId,
            });
          }
          if (lost || !hasMore || events.length === 0) break;
          after = lastScanned;
        }
        if (!lost && lastScanned !== cursor) {
          await db
            .update(schema.consumerRules)
            .set({ cursor: lastScanned })
            .where(
              and(eq(schema.consumerRules.id, rule.id), eq(schema.consumerRules.cursor, cursor)),
            );
        }
      }

      ctx.invalidateQueries({
        queryKeys: [["bus"], ["consumers"], ["consumer-rules"], ["bus-health"], ["tasks"]],
      });
      return { results, rulesFired, totalProcessed };
    },
  }),

  createConsumerRule: defineAction({
    description:
      "Creates a subscription rule for the rules engine: a name, an event-type pattern (one bus event type, or '*' for every type), an optional task filter, and a destination — a task id, or same-task when destinationTaskId is omitted. The only action kind in v1 is 'thread-note': when runConsumers evaluates a matching event it appends one note entry to the destination task's thread. Rules start enabled with cursor 0, so the next run evaluates the bus from its start point. Rules ship empty — none are seeded.",
    request: z.object({
      // Single-line names only (PR #135 review F-77): the name is
      // interpolated into system-authored notes, so it must never
      // carry line structure of its own.
      name: z
        .string()
        .trim()
        .min(1)
        .max(120)
        .refine((v) => !/[\u0000-\u001f\u007f]/.test(v), "Rule names must be single-line text."),
      eventTypePattern: z.string().trim().min(1).max(40),
      taskIdFilter: z.number().int().positive().optional(),
      destinationTaskId: z.number().int().positive().optional(),
    }),
    response: z.object({ rule: consumerRuleOut }),
    handler: async (ctx, args): Promise<{ rule: ConsumerRuleOut }> => {
      // Rules write system-authored notes onto task threads (PR #135
      // review F-77): creating them is an owner act.
      const db = ctx.db<typeof schema>();
      if (
        args.eventTypePattern !== "*" &&
        !schema.BUS_EVENT_TYPES.includes(args.eventTypePattern as BusEventType)
      ) {
        throw new Error(
          `"${args.eventTypePattern}" is not a bus event type in the schema registry — use a registered type or '*'.`,
        );
      }
      for (const taskId of [args.taskIdFilter, args.destinationTaskId]) {
        if (taskId === undefined) continue;
        const [task] = await db
          .select({ id: schema.tasks.id })
          .from(schema.tasks)
          .where(eq(schema.tasks.id, taskId));
        if (!task) throw new Error(`Task #${taskId} no longer exists.`);
      }
      const [row] = await db
        .insert(schema.consumerRules)
        .values({
          name: args.name,
          eventTypePattern: args.eventTypePattern,
          taskIdFilter: args.taskIdFilter ?? null,
          actionKind: "thread-note",
          destinationTaskId: args.destinationTaskId ?? null,
          cursor: 0,
          enabled: true,
        })
        .returning();
      if (!row) throw new Error("createConsumerRule: insert returned no rows");
      ctx.invalidateQueries({ queryKeys: [["consumer-rules"], ["bus-health"]] });
      return { rule: toConsumerRuleOut(row) };
    },
  }),

  listConsumerRules: defineAction({
    description:
      "Lists the subscription rules, oldest first: name, event-type pattern, optional task filter, the thread-note action kind, destination (a task or same-task), the rule's own evaluation cursor, and its enabled flag. Rules ship empty — the list is empty until one is created.",
    request: z.object({}),
    response: z.object({ rules: z.array(consumerRuleOut) }),
    handler: async (ctx): Promise<{ rules: ConsumerRuleOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.consumerRules)
        .orderBy(asc(schema.consumerRules.id));
      return { rules: rows.map(toConsumerRuleOut) };
    },
  }),

  deleteConsumerRule: defineAction({
    description:
      "Deletes one subscription rule by id. Notes the rule already fired stay on their threads — only the rule is removed, so it fires nothing further.",
    request: z.object({ ruleId: z.number().int().positive() }),
    response: z.object({ ok: z.literal(true) }),
    handler: async (ctx, args): Promise<{ ok: true }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.consumerRules)
        .where(eq(schema.consumerRules.id, args.ruleId));
      if (!row) throw new Error("That rule no longer exists.");
      await db
        .delete(schema.consumerRules)
        .where(eq(schema.consumerRules.id, args.ruleId));
      ctx.invalidateQueries({ queryKeys: [["consumer-rules"], ["bus-health"]] });
      return { ok: true };
    },
  }),

  setConsumerRuleEnabled: defineAction({
    description:
      "Enables or disables one subscription rule by id. A disabled rule is not evaluated by runConsumers and its cursor stays where it was, so events that arrive while it is disabled are evaluated when it is re-enabled and run.",
    request: z.object({
      ruleId: z.number().int().positive(),
      enabled: z.boolean(),
    }),
    response: z.object({ rule: consumerRuleOut }),
    handler: async (ctx, args): Promise<{ rule: ConsumerRuleOut }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.consumerRules)
        .where(eq(schema.consumerRules.id, args.ruleId));
      if (!row) throw new Error("That rule no longer exists.");
      const [updated] = await db
        .update(schema.consumerRules)
        .set({ enabled: args.enabled })
        .where(eq(schema.consumerRules.id, args.ruleId))
        .returning();
      if (!updated) throw new Error("setConsumerRuleEnabled: update returned no rows");
      ctx.invalidateQueries({ queryKeys: [["consumer-rules"], ["bus-health"]] });
      return { rule: toConsumerRuleOut(updated) };
    },
  }),

  getBusHealth: defineAction({
    description:
      "Returns the Bus & Health payload, all computed at read time from real data: bus stats (totals, per-type counts, latest globalSeq, DLQ depth, bus start point, owner.reply_received count); per-consumer lag (latest globalSeq minus cursor) with processed totals; sync lag (ages of the most recent thread entry and most recent bus event); hook status labelled 'evidenced in-Space' (the Space cannot read host hook files — it shows the latest reconcile-visible signals: most recent entry time and most recent tracker-sync record time); queue depths (DLQ depth, stored pending approvals); tool-call error rates over the last 24h and overall, reusing the telemetry computation; the read-time audit-chain linkage (per task, bus events since its chain genesis and head — the chain itself is never touched); and replay readiness from the replay-feeder's cursor. Nothing is fabricated; anything without a source is null.",
    request: z.object({}),
    response: busHealthOut,
    handler: async (ctx): Promise<BusHealthOut> => {
      return computeBusHealth(ctx);
    },
  }),

  getApiSurface: defineAction({
    description:
      "Returns the documented external-ingestion contract for this Space: the actions an external tool or agent framework may call to log work (createTask, logUpdate, logToolCall, startToolCall, completeToolCall, setTaskStatus, setWaveStatus), each with its required and optional arguments and a copyable example invocation payload, plus the authentication model stated honestly — calls are authenticated by the caller's own Muse session / Space action invocation path; no shared local token is stored in Space data, and any future token check must live in the calling gateway, not in Space data. Read-only: nothing is stored and no entries are created.",
    request: z.object({}),
    response: z.object({ surface: apiSurface }),
    handler: async (): Promise<{ surface: ApiSurface }> => {
      return { surface: buildApiSurface() };
    },
  }),

  recordUpliftGraph: defineAction({
    description:
      "Records one uplift graph snapshot (Wave 32) for an Ultrathink uplift loop: the Graph of Thought (nodes/edges) and wave tree exactly as the loop reported them, recorded by the coordinator as the loop reports them. The snapshot is APPENDED to uplift_graphs — rows are never replaced, so multiple snapshots per session show the graph growing. sessionId (the ultrathink session/loop id) is required, and at least one of nodes / waves must be non-empty — a snapshot with neither is rejected. taskId is optional (nullable): the Space task the uplift belongs to, when it has one. recordedAt is stamped server-side. Records silently — no thread entry is written.",
    request: z.object({
      snapshot: upliftGraphInput,
    }),
    response: z.object({ snapshot: upliftGraphOut }),
    handler: async (
      ctx,
      args,
    ): Promise<{ snapshot: UpliftGraphOut }> => {
      // Coordinator-recorded snapshots are owner-gated with the
      // sibling recorders (PR #135 review F-86).
      const db = ctx.db<typeof schema>();
      const snap = args.snapshot;
      if (snap.nodes.length === 0 && snap.waves.length === 0) {
        throw new Error(
          "An uplift graph snapshot needs at least one node or one wave-tree entry — a snapshot with neither is rejected.",
        );
      }
      if (snap.taskId !== undefined && snap.taskId !== null) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, snap.taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.upliftGraphs)
        .values({
          sessionId: snap.sessionId,
          taskId: snap.taskId ?? null,
          phase: snap.phase,
          nodes: snap.nodes,
          edges: snap.edges,
          waves: snap.waves,
          recordedBy: snap.recordedBy,
          sourceNote: snap.sourceNote,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The uplift graph snapshot could not be recorded.");
      ctx.invalidateQueries({
        queryKeys: [["uplift-graph"], ["uplift-sessions"]],
      });
      return { snapshot: toUpliftGraphOut(row) };
    },
  }),

  getUpliftGraph: defineAction({
    description:
      "Returns the recorded uplift graph (Wave 32) for one session or one task. By sessionId: that session's LATEST snapshot, every snapshot for the session oldest-first (for the stepper), the snapshotCount, and the latest snapshot's age (ageSeconds, computed at read time). By taskId: the latest snapshot recorded for that task (across its sessions), plus that snapshot's session's full snapshot sequence. With neither argument, the latest snapshot overall. Never fabricates: when nothing matches, recorded is false, snapshot is null and snapshots is empty.",
    request: z.object({
      sessionId: z.string().trim().min(1).optional(),
      taskId: z.number().int().positive().optional(),
    }),
    response: upliftGraphResponse,
    handler: async (ctx, args): Promise<UpliftGraphResponseOut> => {
      const db = ctx.db<typeof schema>();
      let sessionId = args.sessionId;
      if (sessionId === undefined && args.taskId !== undefined) {
        const [latestForTask] = await db
          .select()
          .from(schema.upliftGraphs)
          .where(eq(schema.upliftGraphs.taskId, args.taskId))
          .orderBy(desc(schema.upliftGraphs.id))
          .limit(1);
        if (!latestForTask) {
          return {
            recorded: false,
            snapshot: null,
            snapshots: [],
            snapshotCount: 0,
            ageSeconds: null,
          };
        }
        sessionId = latestForTask.sessionId;
      }
      const rows = sessionId !== undefined
        ? await db
            .select()
            .from(schema.upliftGraphs)
            .where(eq(schema.upliftGraphs.sessionId, sessionId))
            .orderBy(asc(schema.upliftGraphs.id))
        : await db
            .select()
            .from(schema.upliftGraphs)
            .orderBy(asc(schema.upliftGraphs.id));
      if (rows.length === 0) {
        return {
          recorded: false,
          snapshot: null,
          snapshots: [],
          snapshotCount: 0,
          ageSeconds: null,
        };
      }
      // With no selector at all, the session is the one owning the most
      // recent snapshot overall.
      const targetSessionId = sessionId ?? rows[rows.length - 1]?.sessionId;
      const sessionRows =
        sessionId !== undefined
          ? rows
          : rows.filter((r) => r.sessionId === targetSessionId);
      const latest = sessionRows[sessionRows.length - 1];
      if (!latest) {
        return {
          recorded: false,
          snapshot: null,
          snapshots: [],
          snapshotCount: 0,
          ageSeconds: null,
        };
      }
      return {
        recorded: true,
        snapshot: toUpliftGraphOut(latest),
        snapshots: sessionRows.map(toUpliftGraphOut),
        snapshotCount: sessionRows.length,
        ageSeconds: Math.max(
          0,
          Math.floor((Date.now() - latest.recordedAt.getTime()) / 1000),
        ),
      };
    },
  }),

  listUpliftSessions: defineAction({
    description:
      "Lists every uplift session with recorded graph snapshots (Wave 32): per session, the LATEST snapshot's phase, node count, wave count, taskId and recordedBy/recordedAt, the session's total snapshotCount, and the latest snapshot's age (ageSeconds, computed at read time). Sessions are ordered by their latest snapshot, most recent first. An empty store returns an empty list — sessions are never fabricated.",
    request: z.object({}),
    response: upliftSessionsResponse,
    handler: async (ctx): Promise<UpliftSessionsResponseOut> => {
      const db = ctx.db<typeof schema>();
      const rows = await db
        .select()
        .from(schema.upliftGraphs)
        .orderBy(asc(schema.upliftGraphs.id));
      const bySession = new Map<string, UpliftGraphRow[]>();
      for (const row of rows) {
        const list = bySession.get(row.sessionId);
        if (list) list.push(row);
        else bySession.set(row.sessionId, [row]);
      }
      const now = Date.now();
      const sessions: UpliftSessionSummaryOut[] = [];
      for (const [sessionId, list] of bySession) {
        const latest = list[list.length - 1];
        if (!latest) continue;
        sessions.push({
          sessionId,
          taskId: latest.taskId,
          phase: latest.phase,
          nodeCount: latest.nodes.length,
          waveCount: latest.waves.length,
          snapshotCount: list.length,
          recordedBy: latest.recordedBy,
          recordedAt: latest.recordedAt.toISOString(),
          ageSeconds: Math.max(
            0,
            Math.floor((now - latest.recordedAt.getTime()) / 1000),
          ),
        });
      }
      sessions.sort((a, b) => b.recordedAt.localeCompare(a.recordedAt));
      return { sessions };
    },
  }),

  recordCiSnapshot: defineAction({
    description:
      "Records one CI snapshot (Wave 33) of GitHub Actions state for a repo/PR, read host-side by the coordinator via the gh API (bounded reads at record time — the Space itself makes no gh calls, holds no tokens and runs no polling). The snapshot is APPENDED to ci_snapshots — rows are never replaced. repo must be in owner/name form and runId (the GitHub Actions run id) is required. checksSummary is stored exactly as the caller computed it from the jobs/checks it read; driverVerdict is stored only when the coordinator supplies one evidenced from the programme's own record — the Space never computes a verdict. When taskId is passed AND the snapshot's conclusion changed versus the previous snapshot for that repo+PR, exactly ONE note entry summarising the change is appended to that task's thread; a first snapshot for a repo+PR and a same-conclusion snapshot stay silent (the change-only rule keeps threads clean). recordedAt is stamped server-side.",
    request: z.object({
      snapshot: ciSnapshotInput,
    }),
    response: z.object({
      snapshot: ciSnapshotOut,
      noteAppended: z.boolean(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ snapshot: CiSnapshotOut; noteAppended: boolean }> => {
      const db = ctx.db<typeof schema>();
      // Snapshot recorders write system-authored notes (PR #135
      // review F-85): owner-gated, and their note bodies are
      // flattened via flattenNoteText.
      const snap = args.snapshot;
      const taskId = snap.taskId ?? null;
      if (taskId !== null) {
        const [task] = await db
          .select()
          .from(schema.tasks)
          .where(eq(schema.tasks.id, taskId));
        if (!task) throw new Error("That task no longer exists.");
      }
      const prNumber = snap.prNumber ?? null;
      // The previous snapshot for this repo+PR (any task link) decides the
      // change-only thread note: the note fires only when a previous
      // snapshot exists and its conclusion differs from the new one.
      const repoRows = await db
        .select()
        .from(schema.ciSnapshots)
        .where(eq(schema.ciSnapshots.repo, snap.repo))
        .orderBy(desc(schema.ciSnapshots.id));
      const previous = repoRows.find((r) => r.prNumber === prNumber) ?? null;
      const conclusion = snap.conclusion ?? null;
      const conclusionChanged =
        previous !== null && previous.conclusion !== conclusion;
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.ciSnapshots)
        .values({
          repo: snap.repo,
          prNumber,
          runId: String(snap.runId),
          workflowName: snap.workflowName,
          status: snap.status,
          conclusion,
          headSha: snap.headSha,
          jobs: snap.jobs,
          checksSummary: snap.checksSummary,
          driverVerdict: snap.driverVerdict ?? null,
          driverNote: snap.driverNote ?? null,
          taskId,
          recordedBy: snap.recordedBy,
          sourceNote: snap.sourceNote,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The CI snapshot could not be recorded.");
      let noteAppended = false;
      if (taskId !== null && conclusionChanged && previous) {
        const cs = snap.checksSummary;
        await appendEntry(ctx, {
          taskId,
          kind: "note",
          author: "system",
          body:
            flattenNoteText(
            `CI update — ${snap.repo}${prNumber !== null ? ` PR #${prNumber}` : " (branch run)"}: ` +
            `workflow "${snap.workflowName}" run ${String(snap.runId)} conclusion changed ` +
            `${previous.conclusion ?? "none recorded"} → ${conclusion ?? "none recorded"} ` +
            `(status ${snap.status}). Checks: ${cs.passed} passed, ${cs.failed} failed, ` +
            `${cs.pending} pending of ${cs.total}.` +
            (snap.headSha ? ` Head ${snap.headSha}.` : "") +
            (snap.driverVerdict
              ? ` Review driver verdict ${snap.driverVerdict} (as recorded).`
              : "") +
            ` Recorded by ${snap.recordedBy} from a bounded gh API read.` +
            (snap.sourceNote ? ` ${snap.sourceNote}` : ""))
        });
        noteAppended = true;
        invalidateTask(ctx, taskId);
      }
      ctx.invalidateQueries({ queryKeys: [["ci-status"]] });
      return { snapshot: toCiSnapshotOut(row), noteAppended };
    },
  }),

  getCiStatus: defineAction({
    description:
      "Returns the recorded CI state (Wave 33): per repo+PR (branch-level runs with no PR form their own group), the LATEST appended snapshot, the total snapshotCount for that repo+PR, and the latest snapshot's age (ageSeconds, computed at read time — the UI warns past 60 minutes). Optional filters: taskId (only snapshots linked to that task) and repo (only that repo). Groups are ordered failures first (latest conclusion 'failure'), then most recently recorded. Never fabricates: an empty store (or no matching filter) returns an empty groups list.",
    request: z.object({
      taskId: z.number().int().positive().optional(),
      repo: z
        .string()
        .trim()
        .regex(
          /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/,
          "repo must be in owner/name form (e.g. swcstudiospace/agent-tasks).",
        )
        .optional(),
    }),
    response: ciStatusResponse,
    handler: async (ctx, args): Promise<CiStatusResponseOut> => {
      const db = ctx.db<typeof schema>();
      let rows = await db
        .select()
        .from(schema.ciSnapshots)
        .orderBy(asc(schema.ciSnapshots.id));
      if (args.repo !== undefined) {
        rows = rows.filter((r) => r.repo === args.repo);
      }
      if (args.taskId !== undefined) {
        rows = rows.filter((r) => r.taskId === args.taskId);
      }
      const byKey = new Map<string, CiSnapshotRow[]>();
      for (const row of rows) {
        const key = `${row.repo} ${row.prNumber === null ? "branch" : row.prNumber}`;
        const list = byKey.get(key);
        if (list) list.push(row);
        else byKey.set(key, [row]);
      }
      const now = Date.now();
      const groups: CiGroupStatusOut[] = [];
      for (const list of byKey.values()) {
        const latest = list[list.length - 1];
        if (!latest) continue;
        groups.push({
          repo: latest.repo,
          prNumber: latest.prNumber,
          taskId: latest.taskId,
          latest: toCiSnapshotOut(latest),
          snapshotCount: list.length,
          ageSeconds: Math.max(
            0,
            Math.floor((now - latest.recordedAt.getTime()) / 1000),
          ),
        });
      }
      // Failures first, then most recently recorded first.
      groups.sort((a, b) => {
        const aFail = a.latest.conclusion === "failure" ? 0 : 1;
        const bFail = b.latest.conclusion === "failure" ? 0 : 1;
        if (aFail !== bFail) return aFail - bFail;
        return b.latest.recordedAt.localeCompare(a.latest.recordedAt);
      });
      return { groups };
    },
  }),

  recordRepoTree: defineAction({
    description:
      "Records one repo tree snapshot (Wave 34) browsed host-side by the coordinator over the existing SSH channel and APPENDS it to repo_trees — snapshots are never replaced, so getRepoTree reads the latest per rootLabel. rootLabel names the tree root (e.g. 'vps:~/src/repos'); entries is a flat list of { path, kind: 'dir'|'file', sizeBytes? } — the client builds the tree. recordedAt is stamped server-side. This Space reads no filesystem itself.",
    request: z.object({
      rootLabel: z.string().trim().min(1, "rootLabel is required — the tree root, e.g. 'vps:~/src/repos'."),
      entries: z.array(repoTreeEntry).max(20000),
      recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
      sourceNote: z.string().default(""),
    }),
    response: z.object({ tree: repoTreeOut }),
    handler: async (ctx, args): Promise<{ tree: RepoTreeOut }> => {
      // Coordinator-recorded snapshots are owner-gated with the
      // sibling recorders (PR #135 review F-86).
      const db = ctx.db<typeof schema>();
      const recordedAt = new Date();
      const [row] = await db
        .insert(schema.repoTrees)
        .values({
          rootLabel: args.rootLabel,
          entries: args.entries,
          recordedBy: args.recordedBy,
          sourceNote: args.sourceNote,
          recordedAt,
        })
        .returning();
      if (!row) throw new Error("The repo tree snapshot could not be recorded.");
      ctx.invalidateQueries({ queryKeys: [["repo-tree"]] });
      return {
        tree: {
          id: row.id,
          rootLabel: row.rootLabel,
          entries: row.entries,
          recordedBy: row.recordedBy,
          sourceNote: row.sourceNote,
          recordedAt: recordedAt.toISOString(),
        },
      };
    },
  }),

  recordRepoFile: defineAction({
    description:
      "Records one file's content (Wave 34) read host-side by the coordinator over the existing SSH channel, read-only. One row per (rootLabel, path): recording the same path again replaces the stored content (latest record wins). Content over 100 KB is rejected with a clear error — truncate host-side and set truncated: true instead. recordedAt is stamped server-side. This Space reads no filesystem itself.",
    request: z.object({
      rootLabel: z.string().trim().min(1, "rootLabel is required — the tree root this file belongs to."),
      path: z.string().trim().min(1, "path is required — the file path within the root."),
      content: z.string(),
      truncated: z.boolean().default(false),
      recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this file."),
    }),
    response: z.object({
      file: z.object({
        rootLabel: z.string(),
        path: z.string(),
        truncated: z.boolean(),
        recordedBy: z.string(),
        recordedAt: z.string(),
      }),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{
      file: {
        rootLabel: string;
        path: string;
        truncated: boolean;
        recordedBy: string;
        recordedAt: string;
      };
    }> => {
      const byteLength = new TextEncoder().encode(args.content).length;
      if (byteLength > REPO_FILE_MAX_BYTES) {
        throw new Error(
          `File content is ${byteLength} bytes, over the 100 KB (102400 byte) cap. Truncate the file host-side and record it with truncated: true instead.`,
        );
      }
      const db = ctx.db<typeof schema>();
      const recordedAt = new Date();
      await db
        .insert(schema.repoFiles)
        .values({
          rootLabel: args.rootLabel,
          path: args.path,
          content: args.content,
          truncated: args.truncated,
          recordedBy: args.recordedBy,
          recordedAt,
        })
        .onConflictDoUpdate({
          target: [schema.repoFiles.rootLabel, schema.repoFiles.path],
          set: {
            content: args.content,
            truncated: args.truncated,
            recordedBy: args.recordedBy,
            recordedAt,
          },
        });
      ctx.invalidateQueries({ queryKeys: [["repo-file"]] });
      return {
        file: {
          rootLabel: args.rootLabel,
          path: args.path,
          truncated: args.truncated,
          recordedBy: args.recordedBy,
          recordedAt: recordedAt.toISOString(),
        },
      };
    },
  }),

  getRepoTree: defineAction({
    description:
      "Returns the latest recorded repo tree snapshot (Wave 34) for a rootLabel (default 'vps:~/src/repos'), with its age (ageSeconds, computed at read time). Never fabricates: when no snapshot has been recorded for that root, recorded is false and tree is null.",
    request: z.object({
      rootLabel: z.string().trim().min(1).default("vps:~/src/repos"),
    }),
    response: repoTreeResponse,
    handler: async (ctx, args): Promise<RepoTreeResponseOut> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.repoTrees)
        .where(eq(schema.repoTrees.rootLabel, args.rootLabel))
        .orderBy(desc(schema.repoTrees.id))
        .limit(1);
      if (!row) return { recorded: false, tree: null, ageSeconds: null };
      return {
        recorded: true,
        tree: {
          id: row.id,
          rootLabel: row.rootLabel,
          entries: row.entries,
          recordedBy: row.recordedBy,
          sourceNote: row.sourceNote,
          recordedAt: row.recordedAt.toISOString(),
        },
        ageSeconds: Math.max(
          0,
          Math.floor((Date.now() - row.recordedAt.getTime()) / 1000),
        ),
      };
    },
  }),

  getRepoFile: defineAction({
    description:
      "Returns one recorded file's content (Wave 34) by rootLabel + path, with its recorded-at age (ageSeconds, computed at read time). When no content has been recorded for that path, returns { recorded: false } — content is never fabricated.",
    request: z.object({
      rootLabel: z.string().trim().min(1),
      path: z.string().trim().min(1),
    }),
    response: repoFileResponse,
    handler: async (ctx, args): Promise<RepoFileResponseOut> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.repoFiles)
        .where(
          and(
            eq(schema.repoFiles.rootLabel, args.rootLabel),
            eq(schema.repoFiles.path, args.path),
          ),
        );
      if (!row) return { recorded: false };
      return {
        recorded: true,
        file: {
          rootLabel: row.rootLabel,
          path: row.path,
          content: row.content,
          truncated: row.truncated,
          recordedBy: row.recordedBy,
          recordedAt: row.recordedAt.toISOString(),
          ageSeconds: Math.max(
            0,
            Math.floor((Date.now() - row.recordedAt.getTime()) / 1000),
          ),
        },
      };
    },
  }),

  requestTerminalCommand: defineAction({
    description:
      "Queues a terminal command request (Wave 34). This Space executes NOTHING — the request is stored with status 'queued' and is executed by a Muse session over the existing SSH channel under the normal approval gates; destructive commands keep their gates. There is no interactive PTY in this runtime. Validates a non-empty command; cwd is optional.",
    request: z.object({
      command: z.string().trim().min(1, "command is required — the command to queue for execution by a Muse session."),
      cwd: z.string().trim().min(1).nullable().optional(),
      requestedBy: z.string().trim().default(""),
    }),
    response: z.object({ request: terminalRequestOut }),
    handler: async (ctx, args): Promise<{ request: TerminalRequestOut }> => {
      // The terminal queue is an owner request surface (PR #135
      // review F-33): queued commands are executed by a privileged
      // host-side session, so queueing requires an owner principal,
      // and requestedBy is stamped from the verified caller — never
      // from free text the caller supplies.
      const principal = requireOwnerPrincipal(ctx, "requestTerminalCommand");
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .insert(schema.terminalRequests)
        .values({
          command: args.command,
          cwd: args.cwd ?? null,
          requestedBy: principal.label,
          status: "queued",
        })
        .returning();
      if (!row) throw new Error("The terminal request could not be queued.");
      ctx.invalidateQueries({ queryKeys: [["terminal-requests"]] });
      return { request: toTerminalRequestOut(row) };
    },
  }),

  recordTerminalResult: defineAction({
    description:
      "Records the result of a queued terminal request (Wave 34) after a Muse session executed it over the SSH channel: status done/error/refused, the output (capped at 20 KB — longer output is truncated to the cap), and recordedBy (who executed it). Refuses to overwrite a completed request: only a request still 'queued' can be completed, exactly once.",
    request: z.object({
      id: z.number().int().positive(),
      status: z.enum(["done", "error", "refused"]),
      output: z.string().nullable().optional(),
      recordedBy: z.string().trim().min(1, "recordedBy is required — who executed the command."),
    }),
    response: z.object({ request: terminalRequestOut }),
    handler: async (ctx, args): Promise<{ request: TerminalRequestOut }> => {
      // Completing a terminal request is part of the same owner
      // surface (PR #135 review F-33): only an owner principal (the
      // owner's Muse session executes and records these) may record
      // a result.
      const db = ctx.db<typeof schema>();
      const [existing] = await db
        .select()
        .from(schema.terminalRequests)
        .where(eq(schema.terminalRequests.id, args.id));
      if (!existing) throw new Error("That terminal request no longer exists.");
      if (existing.status !== "queued") {
        throw new Error(
          `Terminal request #${args.id} is already completed with status '${existing.status}' — a completed request cannot be overwritten. Queue a new request instead.`,
        );
      }
      const output =
        args.output == null
          ? null
          : args.output.length > TERMINAL_OUTPUT_MAX_CHARS
            ? args.output.slice(0, TERMINAL_OUTPUT_MAX_CHARS)
            : args.output;
      const completedAt = new Date();
      // Exactly-once, enforced by the update itself (PR #135 review
      // F-25): the status predicate is part of the UPDATE, so two
      // concurrent completions cannot both land — the loser's update
      // matches no row.
      const [row] = await db
        .update(schema.terminalRequests)
        .set({
          status: args.status,
          output,
          recordedBy: args.recordedBy,
          completedAt,
        })
        .where(
          and(
            eq(schema.terminalRequests.id, args.id),
            eq(schema.terminalRequests.status, "queued"),
          ),
        )
        .returning();
      if (!row) {
        throw new Error(
          `Terminal request #${args.id} is already completed — a completed request cannot be overwritten. Queue a new request instead.`,
        );
      }
      ctx.invalidateQueries({ queryKeys: [["terminal-requests"]] });
      return { request: toTerminalRequestOut(row) };
    },
  }),

  listTerminalRequests: defineAction({
    description:
      "Lists terminal command requests (Wave 34), newest first, up to limit (default 50). An optional status filter (queued/done/error/refused) narrows the list. Read-only — listing never executes anything.",
    request: z.object({
      status: terminalStatus.optional(),
      limit: z.number().int().positive().max(200).default(50),
    }),
    response: z.object({ requests: z.array(terminalRequestOut) }),
    handler: async (ctx, args): Promise<{ requests: TerminalRequestOut[] }> => {
      const db = ctx.db<typeof schema>();
      const rows = args.status !== undefined
        ? await db
            .select()
            .from(schema.terminalRequests)
            .where(eq(schema.terminalRequests.status, args.status))
            .orderBy(desc(schema.terminalRequests.id))
            .limit(args.limit)
        : await db
            .select()
            .from(schema.terminalRequests)
            .orderBy(desc(schema.terminalRequests.id))
            .limit(args.limit);
      return { requests: rows.map(toTerminalRequestOut) };
    },
  }),

  renameTask: defineAction({
    description:
      "Renames a task (Wave 36): writes the new title through the task record's own title field — the same field createTask writes and every surface (task list, detail header, Board) reads — appends a thread entry recording old → new, and emits a task.renamed bus event. No display-title override layer exists because no surface reads the title from anywhere else.",
    request: z.object({
      taskId: z.number().int().positive(),
      title: z.string().trim().min(1, "Give the task a title.").max(160),
    }),
    response: z.object({ ok: z.literal(true), oldTitle: z.string(), newTitle: z.string() }),
    handler: async (ctx, args): Promise<{ ok: true; oldTitle: string; newTitle: string }> => {
      // A rename lands as a user-authored entry (PR #135 review
      // F-76): the same owner gate as the other user-voice writers.
      const db = ctx.db<typeof schema>();
      const [task] = await db.select().from(schema.tasks).where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const oldTitle = task.title;
      if (oldTitle === args.title) return { ok: true, oldTitle, newTitle: args.title };
      await db
        .update(schema.tasks)
        .set({ title: args.title, updatedAt: new Date() })
        .where(eq(schema.tasks.id, args.taskId));
      const entryId = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "status",
        author: "user",
        body: `Task renamed: "${oldTitle}" → "${args.title}"`,
      });
      await emitEvent(ctx, args.taskId, "task.renamed", {
        taskId: args.taskId,
        oldTitle,
        newTitle: args.title,
        entryId,
      });
      invalidateTask(ctx, args.taskId);
      return { ok: true, oldTitle, newTitle: args.title };
    },
  }),

  recordPlannerAction: defineAction({
    description:
      "Records a Planner move against one wave (Wave 36) and applies it for real. 'resequence' swaps the wave with its neighbour in the persisted wave order (done waves cannot be resequenced). 'split' renames the original wave with a part marker and inserts a new pending wave with the payload's title immediately after it (done waves cannot be split). 'owner-switch' raises a pending approval in the approval inbox carrying the payload's question and options — it decides nothing itself. Every move appends a thread entry and emits a planner.action bus event; the owning session mirrors the change into the programme's state file from that event, because the Space cannot write host files.",
    request: z.object({
      taskId: z.number().int().positive(),
      waveId: z.number().int().positive(),
      action: z.enum(["resequence", "split", "owner-switch"]),
      payload: plannerPayload.default({}),
    }),
    response: z.object({
      ok: z.literal(true),
      entryId: z.number(),
      approvalId: z.number().nullable(),
      newWaveId: z.number().nullable(),
    }),
    handler: async (
      ctx,
      args,
    ): Promise<{ ok: true; entryId: number; approvalId: number | null; newWaveId: number | null }> => {
      // Planner moves append user-authored entries and reshape the
      // plan (PR #135 review F-76): owner-gated like the other
      // user-voice writers.
      const db = ctx.db<typeof schema>();
      const [task] = await db.select().from(schema.tasks).where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      const waveRows = await db
        .select()
        .from(schema.waves)
        .where(eq(schema.waves.taskId, args.taskId))
        .orderBy(asc(schema.waves.position));
      const wave = waveRows.find((w) => w.id === args.waveId);
      if (!wave) throw new Error("That wave no longer exists on this task.");
      const payload: PlannerPayload = args.payload ?? {};

      if (args.action === "resequence") {
        if (wave.status === "done") {
          throw new Error("A done wave cannot be resequenced — its place in the record is settled.");
        }
        const direction = payload.direction;
        if (direction !== "earlier" && direction !== "later") {
          throw new Error("Resequence needs a direction: 'earlier' or 'later'.");
        }
        const idx = waveRows.findIndex((w) => w.id === wave.id);
        const swapIdx = direction === "earlier" ? idx - 1 : idx + 1;
        const neighbour = waveRows[swapIdx];
        if (!neighbour) {
          throw new Error(
            direction === "earlier"
              ? "This wave is already first in the plan."
              : "This wave is already last in the plan.",
          );
        }
        if (neighbour.status === "done") {
          throw new Error("Cannot resequence past a done wave — its place in the record is settled.");
        }
        const now = new Date();
        await db.batch([
          db.update(schema.waves).set({ position: neighbour.position, updatedAt: now }).where(eq(schema.waves.id, wave.id)),
          db.update(schema.waves).set({ position: wave.position, updatedAt: now }).where(eq(schema.waves.id, neighbour.id)),
        ]);
        const entryId = await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "status",
          author: "user",
          body: `Planner: wave ${wave.position} — ${wave.title} resequenced ${direction} (now wave ${neighbour.position}, swapped with wave ${neighbour.position} — ${neighbour.title}). Plan changes are recorded here and mirrored into the programme's state file by the owning session from the bus event.`,
        });
        await emitEvent(ctx, args.taskId, "planner.action", {
          taskId: args.taskId,
          waveId: wave.id,
          action: "resequence",
          entryId,
          detail: `${wave.title}: position ${wave.position} → ${neighbour.position} (${direction})`,
        });
        invalidateTask(ctx, args.taskId);
        return { ok: true, entryId, approvalId: null, newWaveId: null };
      }

      if (args.action === "split") {
        if (wave.status === "done") {
          throw new Error("A done wave cannot be split — its work is already recorded as landed.");
        }
        const newTitle = payload.newTitle?.trim();
        if (!newTitle) throw new Error("Split needs the new wave's title in the payload.");
        const now = new Date();
        const originalTitle = wave.title;
        const markedTitle = /\(part 1\)$/i.test(originalTitle)
          ? originalTitle
          : `${originalTitle} (part 1)`;
        // Shift every later wave down one slot, then insert the new wave
        // immediately after the original. Updates run in descending
        // position order so no two rows ever share a position mid-write.
        const later = waveRows.filter((w) => w.position > wave.position).sort((a, b) => b.position - a.position);
        const statements: BatchItem<"sqlite">[] = [
          db.update(schema.waves).set({ title: markedTitle, updatedAt: now }).where(eq(schema.waves.id, wave.id)),
        ];
        for (const w of later) {
          statements.push(
            db.update(schema.waves).set({ position: w.position + 1, updatedAt: now }).where(eq(schema.waves.id, w.id)),
          );
        }
        const [firstStmt, ...restStmts] = statements;
        if (firstStmt) await db.batch([firstStmt, ...restStmts]);
        const [newWave] = await db
          .insert(schema.waves)
          .values({
            taskId: args.taskId,
            position: wave.position + 1,
            title: newTitle,
            detail: payload.newDetail?.trim() ?? "",
            status: "pending",
          })
          .returning();
        if (!newWave) throw new Error("The split could not create the new wave.");
        const entryId = await appendEntry(ctx, {
          taskId: args.taskId,
          kind: "status",
          author: "user",
          body: `Planner: wave ${wave.position} — ${originalTitle} split. Original continues as "${markedTitle}"; new pending wave ${newWave.position} — ${newTitle} created after it. Plan changes are recorded here and mirrored into the programme's state file by the owning session from the bus event.`,
        });
        await emitEvent(ctx, args.taskId, "planner.action", {
          taskId: args.taskId,
          waveId: wave.id,
          action: "split",
          entryId,
          detail: `${originalTitle} split — new wave ${newWave.position}: ${newTitle}`,
        });
        invalidateTask(ctx, args.taskId);
        return { ok: true, entryId, approvalId: null, newWaveId: newWave.id };
      }

      // owner-switch: raise the decision, decide nothing.
      const question = payload.question?.trim();
      if (!question) throw new Error("Owner-switch needs the decision question in the payload.");
      const options = payload.options ?? [];
      if (options.length < 1) {
        throw new Error("Owner-switch needs at least one option for the owner to choose between.");
      }
      if (
        payload.recommendedOption !== undefined &&
        payload.recommendedOption >= options.length
      ) {
        throw new Error("The recommended option index is outside the options provided.");
      }
      const context =
        payload.context?.trim() ||
        `Planner owner-switch for wave ${wave.position} — ${wave.title} (status: ${wave.status}). Raised from the Planner; the Planner records the decision request and decides nothing itself.`;
      const [approval] = await db
        .insert(schema.approvals)
        .values({
          taskId: args.taskId,
          question,
          options,
          recommendedOption: payload.recommendedOption ?? null,
          context,
          status: "pending",
        })
        .returning();
      if (!approval) throw new Error("The approval could not be raised.");
      const entryId = await appendEntry(ctx, {
        taskId: args.taskId,
        kind: "status",
        author: "user",
        body: `Planner: owner decision requested for wave ${wave.position} — ${wave.title}: "${question}" Approval #${approval.id} is pending in the approval inbox — nothing has been decided. Plan changes are recorded here and mirrored into the programme's state file by the owning session from the bus event.`,
      });
      await emitEvent(ctx, args.taskId, "approval.raised", {
        taskId: args.taskId,
        approvalId: approval.id,
        question,
      });
      await emitEvent(ctx, args.taskId, "planner.action", {
        taskId: args.taskId,
        waveId: wave.id,
        action: "owner-switch",
        entryId,
        detail: `Owner decision requested for wave ${wave.position} — ${wave.title}: ${question}`,
      });
      invalidateTask(ctx, args.taskId);
      ctx.invalidateQueries({ queryKeys: [["approvals"]] });
      return { ok: true, entryId, approvalId: approval.id, newWaveId: null };
    },
  }),

  recordIssueTree: defineAction({
    description:
      "Records a snapshot of a task's Linear / Notion issue tree (Wave 36), as read host-side via the tracking gateway by a Muse session — the Space has no live connector access. Snapshots are append-only; the latest snapshot for a task is what the Issues panel renders. Issues are nested: each node carries its Linear key, title and url, an optional Notion url, an optional status, and children in the same shape. URLs are stored exactly as given and never fetched.",
    request: z.object({
      taskId: z.number().int().positive(),
      recordedBy: z.string().trim().min(1, "recordedBy is required — who recorded this snapshot."),
      sourceNote: z.string().trim().max(1000).default(""),
      issues: issueTreeIssues,
    }),
    response: z.object({ id: z.number() }),
    async handler(ctx, args) {
      const db = ctx.db<typeof schema>();
      const [task] = await db
        .select({ id: schema.tasks.id })
        .from(schema.tasks)
        .where(eq(schema.tasks.id, args.taskId));
      if (!task) throw new Error("That task no longer exists.");
      if (countIssueNodes(args.issues as IssueTreeNodeInput[]) > 500) {
        throw new Error("That issue tree is too large to record (over 500 issues including children).");
      }
      const [row] = await db
        .insert(schema.issueTrees)
        .values({
          taskId: args.taskId,
          issues: args.issues as schema.IssueTreeNode[],
          recordedBy: args.recordedBy,
          sourceNote: args.sourceNote,
        })
        .returning();
      if (!row) throw new Error("The issue tree could not be recorded.");
      ctx.invalidateQueries({ queryKeys: [["issue-tree", args.taskId]] });
      return { id: row.id };
    },
  }),

  getIssueTree: defineAction({
    description:
      "Returns the latest recorded issue-tree snapshot for a task (Wave 36), or { recorded: false } when no snapshot exists — the Issues panel renders its honest empty state from that. Read-only.",
    request: z.object({ taskId: z.number().int().positive() }),
    response: z.union([
      z.object({ recorded: z.literal(false) }),
      z.object({ recorded: z.literal(true), tree: issueTreeOut }),
    ]),
    handler: async (
      ctx,
      args,
    ): Promise<{ recorded: false } | { recorded: true; tree: IssueTreeOut }> => {
      const db = ctx.db<typeof schema>();
      const [row] = await db
        .select()
        .from(schema.issueTrees)
        .where(eq(schema.issueTrees.taskId, args.taskId))
        .orderBy(desc(schema.issueTrees.id))
        .limit(1);
      if (!row) return { recorded: false };
      return { recorded: true, tree: toIssueTreeOut(row) };
    },
  }),
} satisfies ActionsModule);
