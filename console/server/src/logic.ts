// Pure read-model logic for the console server (Wave 74.1, PR #135
// follow-up hardening). Everything in this module is a pure function of
// its arguments — no database, no ctx — so the fleet poll paths in
// actions.ts can feed it SQL aggregates instead of whole tables, and so
// the regression tests in logic.test.ts can pin the behaviours the
// PR #135 review findings (F-69, F-104, F-105, F-107, F-110) name.

export type WaveStatusLike = "pending" | "running" | "done" | "blocked";
export type TaskStatusLike = "waiting" | "running" | "blocked" | "done";

// — Wave transition parsing (F-107) ———————————————————————————————————————
// setWaveStatus writes exactly one canonical form:
//   `Wave ${position} — ${title} [#${waveId}]: ${from} → ${to}`
// The parse anchors on the TRAILING `[#id]: from → to` segment (greedy
// title group), so a title that itself contains ": word → word" (e.g.
// "Migrate config: v1 → v2") can never be mistaken for the transition —
// the previous lazy title group stopped at the first such segment and
// reported the title's own arrow as the status change. Entries written
// before the id was recorded carry no [#id]; for those the parse anchors
// on the trailing ": from → to" at end of body instead.
export function parseWaveTransition(body: string): {
  position: number;
  title: string;
  waveId: number | null;
  from: string;
  to: string;
} | null {
  const withId = body.match(
    /Wave\s+(\d+)\s+—\s+(.+)\s+\[#(\d+)\]:\s+(\w+)\s+→\s+(\w+)/,
  );
  if (withId) {
    const pos = Number(withId[1]);
    const waveId = Number(withId[3]);
    if (!Number.isFinite(pos)) return null;
    return {
      position: pos,
      title: withId[2] ?? "",
      waveId: Number.isFinite(waveId) ? waveId : null,
      from: withId[4] ?? "",
      to: withId[5] ?? "",
    };
  }
  const legacy = body.match(/Wave\s+(\d+)\s+—\s+(.+):\s+(\w+)\s+→\s+(\w+)\s*$/);
  if (!legacy) return null;
  const pos = Number(legacy[1]);
  if (!Number.isFinite(pos)) return null;
  return {
    position: pos,
    title: legacy[2] ?? "",
    waveId: null,
    from: legacy[3] ?? "",
    to: legacy[4] ?? "",
  };
}

// A transition belongs to a wave by its stable id when the entry carries
// one (PR #135 review F-12): positions are display order, not identity.
// Entries written before the id was recorded fall back to position.
export function waveTransitionMatches(
  parsed: { position: number; waveId: number | null },
  wave: { id: number; position: number },
): boolean {
  return parsed.waveId !== null
    ? parsed.waveId === wave.id
    : parsed.position === wave.position;
}

// — Free-text flattening / structured-record sanitising (F-110) ———————————
// Flattens caller-supplied text that will be interpolated into a
// system-authored note (PR #135 review F-85): control characters and
// newlines become spaces, so recorded fields can never forge line
// structure — a fake entry header, a fake system line — inside a note
// the thread renders as system speech.
export function flattenNoteText(text: string): string {
  return text.replace(/[\u0000-\u001f\u007f]+/g, " ");
}

// Sanitises free text that is interpolated into a STRUCTURED status
// entry body (setWaveStatus's wave title, setTaskStatus's note) so the
// caller text can never forge a structured record (PR #135 follow-up
// F-110): on top of flattening, the transition arrow is neutralised
// (parseWaveTransition requires "→"), the "[#id]" token is broken, and
// the canonical task-override phrase is interrupted with a zero-width
// space (invisible in rendering, but the override parser's literal
// match no longer fires on caller text). Legitimate notes and titles
// keep their wording; only the machine-readable syntax is disarmed.
export function sanitizeStructuredText(text: string): string {
  return flattenNoteText(text)
    .replace(/→/g, "->")
    .replace(/\[#/g, "[ #")
    .replace(/task status set to/gi, "task status set\u200b to");
}

// — Claim window (F-104) ——————————————————————————————————————————————————
// The entry id at which a wave claim's support window opens. The window
// opens at the wave's latest non-done transition entry before the done
// entry (its move to running). Waves created in the running state
// (createTask's default, addWave) have NO such entry — no later
// move-to-running is ever recorded — so the window falls back to the
// wave's creation entry: the latest entry written at or before the
// wave row's creation (for createTask, the prompt entry inserted in the
// same batch as the waves). Before this fix the fallback was 0, so work
// recorded for previous waves supported a created-running wave's claim.
export function claimWindowStart(
  entries: { id: number; kind: string; body: string; createdAt: Date }[],
  wave: { id: number; position: number; createdAt: Date },
  cutoff: number,
): number {
  let windowStart = 0;
  for (const e of entries) {
    if (e.kind !== "status" || e.id >= cutoff) continue;
    const parsed = parseWaveTransition(e.body);
    if (parsed && waveTransitionMatches(parsed, wave) && parsed.to !== "done") {
      windowStart = Math.max(windowStart, e.id);
    }
  }
  if (windowStart > 0) return windowStart;
  for (const e of entries) {
    if (e.id >= cutoff) continue;
    if (e.createdAt.getTime() <= wave.createdAt.getTime()) {
      windowStart = Math.max(windowStart, e.id);
    }
  }
  return windowStart;
}

// — Digest entered-in-window detection (F-105) ———————————————————————————
// Given, for one task, the replayed status immediately before and
// immediately after each status entry inside a window (in entry order),
// returns the ids of the entries at which the task ENTERED blocked /
// done. Endpoint-only comparison (the previous digest behaviour) misses
// a task that entered blocked or completed and cleared again inside the
// window; the transition entries themselves are the evidence.
export function findEnteredStatuses(
  steps: { entryId: number; before: TaskStatusLike; after: TaskStatusLike }[],
): { blockedEntryIds: number[]; doneEntryIds: number[] } {
  const blockedEntryIds: number[] = [];
  const doneEntryIds: number[] = [];
  for (const step of steps) {
    if (step.after === "blocked" && step.before !== "blocked") {
      blockedEntryIds.push(step.entryId);
    }
    if (step.after === "done" && step.before !== "done") {
      doneEntryIds.push(step.entryId);
    }
  }
  return { blockedEntryIds, doneEntryIds };
}

// — SQL-aggregate read models (F-69) ——————————————————————————————————————
// The fleet poll paths (listTasks, getTelemetry fleet, getFleetHealth)
// aggregate thread_entries in SQL (GROUP BY task_id with conditional
// sums and min/max timestamps) and hand the tallies here; nothing loads
// whole entry rows to count them in JS any more.

export type EntryAggregate = {
  taskId: number;
  entriesTotal: number;
  updatesCount: number;
  repliesCount: number;
  statusChangesCount: number;
  firstCreatedAt: Date | null;
  lastCreatedAt: Date | null;
  lastCompletedAt: Date | null;
  lastHeartbeatAt: Date | null;
  callTotal: number;
  callOk: number;
  callError: number;
  callRunning: number;
  durationSumMs: number;
  durationCount: number;
  durationMaxMs: number | null;
};

export function emptyEntryAggregate(taskId: number): EntryAggregate {
  return {
    taskId,
    entriesTotal: 0,
    updatesCount: 0,
    repliesCount: 0,
    statusChangesCount: 0,
    firstCreatedAt: null,
    lastCreatedAt: null,
    lastCompletedAt: null,
    lastHeartbeatAt: null,
    callTotal: 0,
    callOk: 0,
    callError: 0,
    callRunning: 0,
    durationSumMs: 0,
    durationCount: 0,
    durationMaxMs: null,
  };
}

export type ToolCallStatsLike = {
  total: number;
  ok: number;
  error: number;
  running: number;
  totalDurationMs: number;
  avgDurationMs: number | null;
  maxDurationMs: number | null;
};

// Same shape and semantics as the row-based computeToolCallStats in
// actions.ts (durations of 0 / null are "no duration recorded" and stay
// out of the averages — the SQL aggregate only sums durationMs > 0).
export function toolCallStatsFromAggregate(
  agg: Pick<
    EntryAggregate,
    | "callTotal"
    | "callOk"
    | "callError"
    | "callRunning"
    | "durationSumMs"
    | "durationCount"
    | "durationMaxMs"
  >,
): ToolCallStatsLike {
  return {
    total: agg.callTotal,
    ok: agg.callOk,
    error: agg.callError,
    running: agg.callRunning,
    totalDurationMs: agg.durationSumMs,
    avgDurationMs:
      agg.durationCount > 0
        ? Math.round(agg.durationSumMs / agg.durationCount)
        : null,
    maxDurationMs: agg.durationCount > 0 ? agg.durationMaxMs : null,
  };
}

// The latest activity instant an aggregate records for a task, floored
// at the task's own updatedAt — the aggregate form of computeLastActivity.
export function lastActivityFromAggregate(
  taskUpdatedAt: Date,
  agg: EntryAggregate,
): Date {
  let latest = taskUpdatedAt;
  for (const d of [agg.lastCreatedAt, agg.lastCompletedAt, agg.lastHeartbeatAt]) {
    if (d && d > latest) latest = d;
  }
  return latest;
}

// Per-task wave tallies, aggregated in SQL (GROUP BY task_id).
export type WaveAggregate = {
  taskId: number;
  total: number;
  done: number;
  running: number;
  blocked: number;
  firstBlockedPosition: number | null;
  currentPosition: number | null;
};

export function emptyWaveAggregate(taskId: number): WaveAggregate {
  return {
    taskId,
    total: 0,
    done: 0,
    running: 0,
    blocked: 0,
    firstBlockedPosition: null,
    currentPosition: null,
  };
}

// The aggregate form of deriveStatus in actions.ts: identical status and
// status-line wording, computed from SQL tallies (firstBlockedPosition is
// the lowest position among blocked waves; currentPosition the lowest
// position among waves not done — the same waves the row-based find()
// returns over position-ordered rows).
export function deriveStatusFromWaveAggregate(
  statusOverride: TaskStatusLike | null,
  agg: WaveAggregate,
): {
  status: TaskStatusLike;
  manual: boolean;
  statusLine: string;
  done: number;
  running: number;
  blocked: number;
  total: number;
} {
  const { total, done, running, blocked } = agg;
  const counts = { done, running, blocked, total };
  const ticked = `${done} of ${total} wave${total === 1 ? "" : "s"} ticked`;
  if (statusOverride) {
    const status = statusOverride;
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
      status: "done",
      manual: false,
      statusLine: `All ${total} wave${total === 1 ? "" : "s"} complete`,
    };
  }
  if (blocked > 0) {
    return {
      ...counts,
      status: "blocked",
      manual: false,
      statusLine: `Wave ${agg.firstBlockedPosition ?? "?"} of ${total} BLOCKED — ${ticked}`,
    };
  }
  if (running > 0 || done > 0) {
    return {
      ...counts,
      status: "running",
      manual: false,
      statusLine:
        total === 0
          ? "No waves yet"
          : `Wave ${agg.currentPosition ?? total} of ${total} RUNNING — ${ticked}`,
    };
  }
  return {
    ...counts,
    status: "waiting",
    manual: false,
    statusLine: total === 0 ? "No waves yet" : `WAITING — ${ticked}`,
  };
}

// Sparkline bucketing (getSparklines, F-69): the SQL side returns one
// row per (task, bucket) with call/error counts, the bucket index
// computed from the task's active span in the query itself. This helper
// is the same bucketing for a task's call timestamps, kept pure so the
// bucket-boundary behaviour is pinned by tests.
export function sparklineBuckets(
  calls: { at: Date; isError: boolean }[],
  buckets: number,
): { callCounts: number[]; errorCounts: number[]; hasData: boolean } {
  const callCounts = Array.from({ length: buckets }, () => 0);
  const errorCounts = Array.from({ length: buckets }, () => 0);
  if (calls.length < 2) return { callCounts, errorCounts, hasData: false };
  const times = calls.map((c) => c.at.getTime());
  const start = Math.min(...times);
  const end = Math.max(...times);
  if (end <= start) return { callCounts, errorCounts, hasData: false };
  const span = end - start;
  calls.forEach((c, i) => {
    const t = times[i] ?? start;
    const idx = Math.min(buckets - 1, Math.floor(((t - start) / span) * buckets));
    callCounts[idx] = (callCounts[idx] ?? 0) + 1;
    if (c.isError) errorCounts[idx] = (errorCounts[idx] ?? 0) + 1;
  });
  return { callCounts, errorCounts, hasData: true };
}
