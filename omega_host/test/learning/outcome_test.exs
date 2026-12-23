defmodule OmegaHost.Learning.OutcomeTest do
  use ExUnit.Case, async: true

  alias OmegaHost.Learning.Outcome

  defp outcome(overrides) do
    Map.merge(
      %{
        "outcome_id" => "outc-1",
        "episode_id" => "ep-1",
        "scorer_kind" => "verifier",
        "scorer_id" => "suite",
        "verdict" => "pass",
        "evidence_refs" => ["ledger://receipts/rcpt-1"],
        "scored_at" => "2026-12-23T10:00:00.000Z",
        "supersedes" => nil
      },
      overrides
    )
  end

  test "score is derived from the verdict, never free-entered" do
    assert Outcome.score_for("pass") == 1.0
    assert Outcome.score_for("partial") == 0.5
    assert Outcome.score_for("fail") == 0.0
    assert Outcome.score_for("refused") == nil
    assert Outcome.score_for("unverifiable") == nil
  end

  test "validate enforces the closed vocabularies and the evidence citation" do
    assert {:ok, o} = Outcome.validate(outcome(%{}))
    assert o["score"] == 1.0
    assert {:error, _} = Outcome.validate(outcome(%{"verdict" => "great"}))
    assert {:error, _} = Outcome.validate(outcome(%{"scorer_kind" => "vibes"}))
    assert {:error, _} = Outcome.validate(outcome(%{"evidence_refs" => []}))
  end

  test "authority order: verifier > gate > downstream > self" do
    self_pass = outcome(%{"outcome_id" => "outc-self", "scorer_kind" => "self"})

    gate_fail =
      outcome(%{"outcome_id" => "outc-gate", "scorer_kind" => "gate", "verdict" => "fail"})

    verifier_partial = outcome(%{"outcome_id" => "outc-ver", "verdict" => "partial"})

    assert Outcome.effective_outcome([self_pass, gate_fail])["outcome_id"] == "outc-gate"

    assert Outcome.effective_outcome([self_pass, gate_fail, verifier_partial])["outcome_id"] ==
             "outc-ver"

    assert Outcome.effective_outcome([self_pass])["outcome_id"] == "outc-self"
  end

  test "superseded outcomes are not effective" do
    old = outcome(%{"outcome_id" => "outc-old", "scored_at" => "2026-12-23T09:00:00.000Z"})

    new =
      outcome(%{
        "outcome_id" => "outc-new",
        "verdict" => "fail",
        "supersedes" => "outc-old",
        "scored_at" => "2026-12-23T11:00:00.000Z"
      })

    assert Outcome.effective_outcome([old, new])["outcome_id"] == "outc-new"
  end

  test "a self outcome can never satisfy a guard, promote, or retire" do
    self_pass = outcome(%{"scorer_kind" => "self"})
    refute Outcome.satisfies_land_guard?(self_pass)
    refute Outcome.can_promote?(self_pass)
    refute Outcome.can_retire?(self_pass)

    assert Outcome.satisfies_land_guard?(outcome(%{"scorer_kind" => "verifier"}))
    assert Outcome.satisfies_land_guard?(outcome(%{"scorer_kind" => "gate"}))
    refute Outcome.satisfies_land_guard?(outcome(%{"scorer_kind" => "downstream"}))
    refute Outcome.satisfies_land_guard?(outcome(%{"verdict" => "partial"}))
    refute Outcome.satisfies_land_guard?(outcome(%{"verdict" => "fail"}))
  end
end
