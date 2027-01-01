// Regression tests for the pure read-model logic (Wave 74.1, PR #135
// follow-up hardening). Run with `bun test` in console/.
// Parsers, sanitiser and the claim window live here; the aggregate
// read models live in logic-aggregates.test.ts (FU-1 split).
import { describe, expect, test } from "bun:test";
import {
  claimWindowStart,
  flattenNoteText,
  parseTaskStatusOverride,
  parseWaveTransition,
  sanitizeStructuredText,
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
