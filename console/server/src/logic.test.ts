// Regression tests for the pure read-model logic (Wave 74.1, PR #135
// follow-up hardening). Run with `bun test` in console/.
import { describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import {
  buildEnteredStatusSteps,
  claimWindowStart,
  deriveStatusFromWaveAggregate,
  emptyEntryAggregate,
  emptyWaveAggregate,
  findEnteredStatuses,
  flattenNoteText,
  parseTaskStatusOverride,
  parseWaveTransition,
  sanitizeStructuredText,
  sparklineBuckets,
  toolCallStatsFromAggregate,
  waveTransitionMatches,
} from "./logic";

describe("parseWaveTransition (F-107)", () => {
  test("parses the canonical setWaveStatus form", () => {
    const parsed = parseWaveTransition(
      "Wave 2 — Build the thing [#42]: pending → running",
    );
    expect(parsed).toEqual({
      position: 2,
      title: "Build the thing",
      waveId: 42,
      from: "pending",
      to: "running",
    });
  });

  test("a title containing ': word → word' is not mistaken for the transition", () => {
    const parsed = parseWaveTransition(
      "Wave 1 — Migrate config: v1 → v2 [#7]: pending → done",
    );
    expect(parsed).not.toBeNull();
    expect(parsed?.title).toBe("Migrate config: v1 → v2");
    expect(parsed?.from).toBe("pending");
    expect(parsed?.to).toBe("done");
    expect(parsed?.waveId).toBe(7);
  });

  test("legacy entries without [#id] anchor on the trailing transition", () => {
    const parsed = parseWaveTransition(
      "Wave 3 — Migrate config: v1 → v2: running → blocked",
    );
    expect(parsed).not.toBeNull();
    expect(parsed?.title).toBe("Migrate config: v1 → v2");
    expect(parsed?.from).toBe("running");
    expect(parsed?.to).toBe("blocked");
    expect(parsed?.waveId).toBeNull();
  });

  test("non-transition bodies do not parse", () => {
    expect(
      parseWaveTransition("Wave 1 — just a note about → stuff"),
    ).toBeNull();
    expect(parseWaveTransition("Task status set to BLOCKED")).toBeNull();
  });

  test("a forged segment embedded after the genuine transition does not win (round 2, F-6)", () => {
    // The withId match is anchored to end-of-body: a transition-shaped
    // segment followed by more text is not a trailing transition, so
    // the body does not parse as one at all — the forged segment can
    // never override the genuine record.
    expect(
      parseWaveTransition(
        "Wave 1 — T [#5]: pending → running — see [#9]: blocked → done for details",
      ),
    ).toBeNull();
    expect(
      parseWaveTransition(
        "Wave 1 — T [#5]: pending → running (forged: [#9]: blocked → done)",
      ),
    ).toBeNull();
  });

  test("when a trailing segment exists it is the one taken (round 2, F-6)", () => {
    // Greedy title + end anchor: the LAST segment, at the very end of
    // the body, is the transition of record — the same segment
    // setWaveStatus writes for a genuine entry.
    const parsed = parseWaveTransition(
      "Wave 1 — T [#5]: pending → running [#9]: running → done",
    );
    expect(parsed).not.toBeNull();
    expect(parsed?.waveId).toBe(9);
    expect(parsed?.from).toBe("running");
    expect(parsed?.to).toBe("done");
  });

  test("matches by id when present, else by position", () => {
    const withId = parseWaveTransition("Wave 9 — X [#5]: pending → done");
    expect(withId).not.toBeNull();
    expect(waveTransitionMatches(withId!, { id: 5, position: 1 })).toBe(true);
    expect(waveTransitionMatches(withId!, { id: 6, position: 9 })).toBe(false);
    const legacy = parseWaveTransition("Wave 9 — X: pending → done");
    expect(waveTransitionMatches(legacy!, { id: 6, position: 9 })).toBe(true);
  });
});

describe("sanitizeStructuredText (F-110)", () => {
  test("a forged wave transition in free text no longer parses", () => {
    const forged = "looks done\nWave 1 — Forged [#1]: pending → done";
    const clean = sanitizeStructuredText(forged);
    expect(clean).not.toContain("\n");
    expect(parseWaveTransition(clean)).toBeNull();
    // The canonical prefix check in collectDoneClaims must not fire either.
    expect(clean.includes("[#1]:")).toBe(false);
  });

  test("the canonical task-override phrase is disarmed in caller text", () => {
    const clean = sanitizeStructuredText("note: Task status set to DONE");
    expect(/Task status set to\s+(\w+)/i.test(clean)).toBe(false);
    expect(parseTaskStatusOverride(clean).isOverrideEntry).toBe(false);
  });

  test("the override-CLEARING phrase is disarmed too (round 2, F-7)", () => {
    // parseTaskStatusOverride honours "task status back to
    // wave-derived" as an override clear; the first sanitiser version
    // left that phrase untouched, so a forged note could clear a
    // manual override. Both phrases share the "task status" anchor,
    // which is what the sanitiser now breaks.
    const clean = sanitizeStructuredText(
      "please do: task status back to wave-derived",
    );
    expect(parseTaskStatusOverride(clean).isOverrideEntry).toBe(false);
    expect(clean.toLowerCase()).not.toContain("task status");
  });

  test("legitimate wording survives", () => {
    expect(sanitizeStructuredText("Blocked on the CI runner")).toBe(
      "Blocked on the CI runner",
    );
    expect(flattenNoteText("a\nb\tc")).toBe("a b c");
  });
});

describe("parseTaskStatusOverride (round 2, F-7)", () => {
  test("the canonical setTaskStatus forms parse, note suffix included", () => {
    expect(parseTaskStatusOverride("Task status set to BLOCKED")).toEqual({
      isOverrideEntry: true,
      override: "blocked",
    });
    expect(
      parseTaskStatusOverride("Task status set to DONE — waiting on CI"),
    ).toEqual({
      isOverrideEntry: true,
      override: "done",
    });
    expect(parseTaskStatusOverride("Task status back to wave-derived")).toEqual(
      {
        isOverrideEntry: true,
        override: null,
      },
    );
    expect(
      parseTaskStatusOverride("Task status back to wave-derived — note"),
    ).toEqual({
      isOverrideEntry: true,
      override: null,
    });
  });

  test("the phrase anywhere but the canonical start position does not parse", () => {
    // The old parse substring-searched the whole body, so a quoted or
    // forged phrase mid-body read as an override (or an override
    // clear). Only the position setTaskStatus writes counts.
    expect(
      parseTaskStatusOverride("Update: Task status set to DONE")
        .isOverrideEntry,
    ).toBe(false);
    expect(
      parseTaskStatusOverride(
        "Quoting the docs: task status back to wave-derived",
      ).isOverrideEntry,
    ).toBe(false);
    expect(
      parseTaskStatusOverride("The task status set to done yesterday")
        .isOverrideEntry,
    ).toBe(false);
    expect(
      parseTaskStatusOverride("Task status set to banana").isOverrideEntry,
    ).toBe(false);
  });
});

describe("claimWindowStart (F-104)", () => {
  const t0 = new Date("2026-12-01T00:00:00Z");
  const at = (mins: number) => new Date(t0.getTime() + mins * 60000);
  const wave = { id: 10, position: 2, createdAt: at(1) };

  test("created-running wave: window opens at its creation entry, not 0", () => {
    const entries = [
      { id: 1, kind: "prompt", body: "the prompt", createdAt: at(0) },
      // A tool call recorded in the same creation batch instant.
      { id: 2, kind: "tool_call", body: "wave 1 work", createdAt: at(0) },
      {
        id: 3,
        kind: "status",
        body: "Wave 1 — First [#9]: running → done",
        createdAt: at(5),
      },
      {
        id: 4,
        kind: "status",
        body: "Wave 2 — Second [#10]: running → done",
        createdAt: at(9),
      },
    ];
    // Round 2 (F-8): the creation entry is identified by KIND and
    // POSITION — the task's first prompt entry (id 1) — not by the
    // old timestamp rule ("latest entry at or before wave.createdAt",
    // which returned 2 here). Support is everything after the prompt
    // entry: the creation batch writes the prompt and all waves
    // together, so nothing recorded after it predates the wave.
    expect(claimWindowStart(entries, wave, 4)).toBe(1);
  });

  test("wave.createdAt earlier than the prompt entry still opens at the prompt entry (round 2, F-8)", () => {
    // Batch members can carry skewed timestamps: here the wave row's
    // createdAt precedes EVERY entry, so the old timestamp fallback
    // found no entry at or before it and opened the window at 0.
    const skewedWave = { id: 10, position: 2, createdAt: at(0) };
    const entries = [
      { id: 1, kind: "prompt", body: "the prompt", createdAt: at(5) },
      { id: 2, kind: "tool_call", body: "later work", createdAt: at(6) },
      {
        id: 4,
        kind: "status",
        body: "Wave 2 — Second [#10]: running → done",
        createdAt: at(9),
      },
    ];
    expect(claimWindowStart(entries, skewedWave, 4)).toBe(1);
  });

  test("identical batch timestamps open at the prompt entry, not a later same-ms entry (round 2, F-8)", () => {
    const sameMsWave = { id: 10, position: 2, createdAt: at(0) };
    const entries = [
      { id: 1, kind: "prompt", body: "the prompt", createdAt: at(0) },
      { id: 2, kind: "uplift", body: "the uplift", createdAt: at(0) },
      {
        id: 5,
        kind: "status",
        body: "Wave 2 — Second [#10]: running → done",
        createdAt: at(0),
      },
    ];
    // The old rule took the LATEST entry at or before wave.createdAt —
    // the uplift entry (2) under identical timestamps. Kind/position
    // takes the prompt entry (1).
    expect(claimWindowStart(entries, sameMsWave, 5)).toBe(1);
  });

  test("no prompt entry: falls back to the task's earliest entry, never a timestamp guess (round 2, F-8)", () => {
    const entries = [
      { id: 7, kind: "update", body: "seeded thread opener", createdAt: at(3) },
      {
        id: 9,
        kind: "status",
        body: "Wave 2 — Second [#10]: running → done",
        createdAt: at(9),
      },
    ];
    expect(claimWindowStart(entries, wave, 9)).toBe(7);
  });

  test("a real move-to-running entry opens the window as before", () => {
    const entries = [
      { id: 1, kind: "prompt", body: "the prompt", createdAt: at(0) },
      {
        id: 5,
        kind: "status",
        body: "Wave 2 — Second [#10]: pending → running",
        createdAt: at(3),
      },
      {
        id: 8,
        kind: "status",
        body: "Wave 2 — Second [#10]: running → done",
        createdAt: at(9),
      },
    ];
    expect(claimWindowStart(entries, wave, 8)).toBe(5);
  });
});

describe("findEnteredStatuses (F-105)", () => {
  test("entered-and-cleared within the window is detected", () => {
    const steps = [
      { entryId: 11, before: "running" as const, after: "blocked" as const },
      { entryId: 12, before: "blocked" as const, after: "running" as const },
      { entryId: 13, before: "running" as const, after: "done" as const },
      { entryId: 14, before: "done" as const, after: "running" as const },
    ];
    // Endpoint comparison (running → running) would report nothing.
    expect(findEnteredStatuses(steps)).toEqual({
      blockedEntryIds: [11],
      doneEntryIds: [13],
    });
  });

  test("staying in a status is not an entry into it", () => {
    const steps = [
      { entryId: 1, before: "blocked" as const, after: "blocked" as const },
    ];
    expect(findEnteredStatuses(steps).blockedEntryIds).toEqual([]);
  });
});

describe("buildEnteredStatusSteps (round 2, F-3/F-13)", () => {
  const t0 = new Date("2026-12-01T00:00:00Z");
  const at = (ms: number) => new Date(t0.getTime() + ms);

  test("replays are bounded by entry id, so same-millisecond neighbours cannot leak", () => {
    // Entries 10 and 11 share one createdAt millisecond. A
    // timestamp-bounded replay cannot separate them; the step builder
    // must bound by id: before(entry) = replay through entry.id - 1,
    // after(entry) = replay through entry.id.
    const entries = [
      { id: 9, kind: "status", body: "earlier", createdAt: at(0) },
      { id: 10, kind: "status", body: "blocks", createdAt: at(100) },
      { id: 11, kind: "status", body: "clears", createdAt: at(100) },
      {
        id: 12,
        kind: "update",
        body: "not a status entry",
        createdAt: at(100),
      },
    ];
    const bounds: number[] = [];
    const replay = (throughEntryId: number) => {
      bounds.push(throughEntryId);
      if (throughEntryId < 10) return "running" as const;
      if (throughEntryId === 10) return "blocked" as const;
      return "running" as const;
    };
    const steps = buildEnteredStatusSteps(entries, at(50), at(100), replay);
    expect(bounds).toEqual([9, 10, 10, 11]);
    expect(steps).toEqual([
      { entryId: 10, before: "running", after: "blocked" },
      { entryId: 11, before: "blocked", after: "running" },
    ]);
    // Entered-and-cleared inside the window is still detected.
    expect(findEnteredStatuses(steps).blockedEntryIds).toEqual([10]);
  });

  test("only in-window status entries produce steps", () => {
    const entries = [
      { id: 1, kind: "status", body: "before window", createdAt: at(0) },
      {
        id: 2,
        kind: "tool_call",
        body: "in window, wrong kind",
        createdAt: at(100),
      },
      { id: 3, kind: "status", body: "in window", createdAt: at(100) },
      { id: 4, kind: "status", body: "after window", createdAt: at(500) },
    ];
    const steps = buildEnteredStatusSteps(
      entries,
      at(50),
      at(200),
      () => "running",
    );
    expect(steps.map((s) => s.entryId)).toEqual([3]);
  });
});

describe("aggregate read models (F-69)", () => {
  test("toolCallStatsFromAggregate matches the row-based semantics", () => {
    const agg = {
      ...emptyEntryAggregate(1),
      callTotal: 10,
      callOk: 6,
      callError: 3,
      callRunning: 1,
      durationSumMs: 900,
      durationCount: 3,
      durationMaxMs: 500,
    };
    expect(toolCallStatsFromAggregate(agg)).toEqual({
      total: 10,
      ok: 6,
      error: 3,
      running: 1,
      totalDurationMs: 900,
      avgDurationMs: 300,
      maxDurationMs: 500,
    });
    const noDurations = {
      ...agg,
      durationSumMs: 0,
      durationCount: 0,
      durationMaxMs: null,
    };
    expect(toolCallStatsFromAggregate(noDurations).avgDurationMs).toBeNull();
    expect(toolCallStatsFromAggregate(noDurations).maxDurationMs).toBeNull();
  });

  test("deriveStatusFromWaveAggregate mirrors deriveStatus wording", () => {
    const blocked = deriveStatusFromWaveAggregate(null, {
      ...emptyWaveAggregate(1),
      total: 4,
      done: 1,
      running: 1,
      blocked: 1,
      firstBlockedPosition: 3,
      currentPosition: 2,
    });
    expect(blocked.status).toBe("blocked");
    expect(blocked.statusLine).toBe(
      "Wave 3 of 4 BLOCKED — 1 of 4 waves ticked",
    );

    const running = deriveStatusFromWaveAggregate(null, {
      ...emptyWaveAggregate(1),
      total: 4,
      done: 1,
      running: 2,
      blocked: 0,
      currentPosition: 2,
    });
    expect(running.statusLine).toBe(
      "Wave 2 of 4 RUNNING — 1 of 4 waves ticked",
    );

    const done = deriveStatusFromWaveAggregate(null, {
      ...emptyWaveAggregate(1),
      total: 2,
      done: 2,
    });
    expect(done.status).toBe("done");
    expect(done.statusLine).toBe("All 2 waves complete");

    const override = deriveStatusFromWaveAggregate("waiting", {
      ...emptyWaveAggregate(1),
      total: 2,
      done: 1,
      running: 1,
      currentPosition: 2,
    });
    expect(override.status).toBe("waiting");
    expect(override.manual).toBe(true);
    expect(override.statusLine).toBe("WAITING — 1 of 2 waves ticked");
  });

  test("deriveStatusFromWaveAggregate: blocked line stays coherent when the position is missing (round 2, F-9)", () => {
    // A coherent SQL aggregate never pairs blocked > 0 with a null
    // firstBlockedPosition (min over the blocked set is non-null, and
    // fetchWaveAggregates coerces at the boundary); the builder's
    // defensive fallback is the current position, never a fabricated
    // wave number.
    const incoherent = deriveStatusFromWaveAggregate(null, {
      ...emptyWaveAggregate(1),
      total: 4,
      done: 1,
      blocked: 1,
      firstBlockedPosition: null,
      currentPosition: 2,
    });
    expect(incoherent.status).toBe("blocked");
    expect(incoherent.statusLine).toBe(
      "Wave 2 of 4 BLOCKED — 1 of 4 waves ticked",
    );
  });

  test("sparklineBuckets buckets by active span and counts errors", () => {
    const t0 = new Date("2026-12-01T00:00:00Z");
    const calls = [
      { at: t0, isError: false },
      { at: new Date(t0.getTime() + 500), isError: true },
      { at: new Date(t0.getTime() + 1000), isError: false },
    ];
    const r = sparklineBuckets(calls, 2);
    expect(r.hasData).toBe(true);
    expect(r.callCounts).toEqual([1, 2]);
    expect(r.errorCounts).toEqual([0, 1]);
    expect(sparklineBuckets([calls[0]!], 12).hasData).toBe(false);
  });
});

describe("sparkline SQL bucket expression vs JS bucketing (round 2, F-5)", () => {
  // getSparklines (actions.ts) buckets in SQL with integer arithmetic:
  //   min(11, cast((ts - minTs) * 12 / (maxTs - minTs) as integer))
  // while sparklineBuckets above buckets in JS with float arithmetic:
  //   min(11, floor(((t - start) / span) * 12))
  // SQLite integer division truncates the EXACT rational; JS floors a
  // double approximation of it — whether the two agree is an empirical
  // question, so this test runs the SQL expression through a real
  // bun:sqlite database and compares full bucket arrays against the
  // JS implementation. If this ever fails, fix the SQL expression in
  // actions.ts (or the JS), not this test's expectations.
  const BUCKETS = 12;
  const sqlBuckets = (calls: { at: Date; isError: boolean }[]) => {
    const db = new Database(":memory:");
    try {
      db.exec(
        "create table calls (ts integer, is_error integer);" +
          "create view spans as select min(ts) as mn, max(ts) as mx from calls;",
      );
      const insert = db.query("insert into calls (ts, is_error) values (?, ?)");
      for (const c of calls) insert.run(c.at.getTime(), c.isError ? 1 : 0);
      const rows = db
        .query(
          `select min(${BUCKETS - 1}, cast((ts - mn) * ${BUCKETS} / (mx - mn) as integer)) as bucket,` +
            " count(*) as calls, coalesce(sum(is_error), 0) as errors" +
            " from calls, spans where mx > mn group by bucket",
        )
        .all() as { bucket: number; calls: number; errors: number }[];
      const callCounts = Array.from({ length: BUCKETS }, () => 0);
      const errorCounts = Array.from({ length: BUCKETS }, () => 0);
      for (const r of rows) {
        callCounts[r.bucket] = r.calls;
        errorCounts[r.bucket] = r.errors;
      }
      return { callCounts, errorCounts };
    } finally {
      db.close();
    }
  };

  test("SQL and JS agree on edge ratios and realistic spans", () => {
    const epoch = 1767225600000; // 2026-01-01T00:00:00Z in ms
    const caseSets: { at: Date; isError: boolean }[][] = [];
    // Exact-ratio edges: offsets whose 12*d/span lands on integers.
    for (const span of [3, 6, 7, 9, 11, 1000]) {
      const calls: { at: Date; isError: boolean }[] = [];
      for (let d = 0; d <= span; d += Math.max(1, Math.floor(span / 24))) {
        calls.push({ at: new Date(epoch + d), isError: d % 3 === 0 });
      }
      calls.push({ at: new Date(epoch + span), isError: true });
      caseSets.push(calls);
    }
    // Deterministic pseudo-random sets over day-scale spans.
    let seed = 42;
    const rand = () => {
      seed = (seed * 1103515245 + 12345) % 2147483648;
      return seed / 2147483648;
    };
    for (let s = 0; s < 25; s++) {
      const span = 60000 + Math.floor(rand() * 3 * 24 * 3600 * 1000);
      const calls: { at: Date; isError: boolean }[] = [];
      const n = 5 + Math.floor(rand() * 40);
      for (let i = 0; i < n; i++) {
        calls.push({
          at: new Date(epoch + Math.floor(rand() * span)),
          isError: rand() < 0.3,
        });
      }
      calls.sort((a, b) => a.at.getTime() - b.at.getTime());
      caseSets.push(calls);
    }
    for (const calls of caseSets) {
      const js = sparklineBuckets(calls, BUCKETS);
      expect(js.hasData).toBe(true);
      expect(sqlBuckets(calls)).toEqual({
        callCounts: js.callCounts,
        errorCounts: js.errorCounts,
      });
    }
  });
});
