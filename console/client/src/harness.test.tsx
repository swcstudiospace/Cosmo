import { render, screen } from "@testing-library/react";
import { describe, expect, test } from "vitest";

// Foundation smoke test (W3 Unit 2): proves the Vitest + Testing Library +
// jsdom rendering path works. This tests the harness, not product behaviour;
// per-view parity component tests arrive with their tranches (ADR-5).
function HarnessProbe() {
  return <div data-testid="harness-probe">console toolchain harness</div>;
}

describe("vitest + testing-library harness (foundation smoke)", () => {
  test("renders into jsdom", () => {
    render(<HarnessProbe />);
    expect(screen.getByTestId("harness-probe")).toHaveTextContent(
      "console toolchain harness",
    );
  });
});
