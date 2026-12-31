import { describe, expect, test } from "vitest";
import { api } from "./api";

// Foundation smoke test (W3 Unit 2): proves the Vitest harness loads a real
// client module — the typed action client — under jsdom. Component parity
// suites arrive with the extraction tranches (ADR-3 §2, ADR-5).
describe("typed action client (foundation smoke)", () => {
  test("constructs a callable proxy for declared actions", () => {
    expect(typeof api.listTasks).toBe("function");
    expect(typeof api.getTask).toBe("function");
  });
});
