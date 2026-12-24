defmodule CosmoHost.Learning.K11Test do
  @moduledoc """
  K11 — the conformance addition proposed in design §1.4, written as
  a host-suite test so the conformance kit's owners can adopt it
  verbatim:

  > K11 — for an outcome-typed graph, LAND with a fail-outcome ref
  > is refused; LAND with a verifier-pass ref succeeds; a self-pass
  > ref is refused (a self outcome can never satisfy a guard);
  > history == ledger == flow still holds for the refusal (refusals
  > are receipts, not transitions). A graph with no declared policy
  > keeps the existence policy exactly.

  The guard layer under test is the same function the harness calls
  (`CosmoHost.Learning.LandGuard.check/3`); the ledger lookups are
  injected here so the test runs in the unit suite, and the live
  ledger behaviour is proven by the wave's proof episode.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Learning.LandGuard

  @graph "lc-forge-demo"
  @node @graph <> "/artefact"

  defp outcome(overrides) do
    {:ok,
     Map.merge(
       %{
         "outcome_id" => "outc-x",
         "verdict" => "pass",
         "scorer_kind" => "verifier",
         "scorer_id" => "kit",
         "episode_id" => "ep-1",
         "evidence_refs" => ["ledger://receipts/rcpt-1"],
         "scored_at" => "2026-12-23T10:00:00.000Z"
       },
       overrides
     )}
  end

  defp opts(policy, outcome_result) do
    [
      policy_fun: fn _graph -> policy end,
      outcome_fun: fn _id -> outcome_result end
    ]
  end

  test "K11: LAND on an outcome-typed graph is refused on fail-verdict evidence" do
    assert {:refused, why} =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{"verdict" => "fail"}))
             )

    assert why =~ "A-1"
  end

  test "K11: LAND on an outcome-typed graph is refused on self-pass evidence" do
    assert {:refused, _} =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{"scorer_kind" => "self"}))
             )
  end

  test "K11: LAND on an outcome-typed graph is refused on partial and downstream evidence" do
    assert {:refused, _} =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{"verdict" => "partial"}))
             )

    assert {:refused, _} =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{"scorer_kind" => "downstream"}))
             )
  end

  test "K11: LAND on an outcome-typed graph passes layer 3 on verifier-pass and gate-pass evidence" do
    assert :ok =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{}))
             )

    assert :ok =
             LandGuard.check(
               @node,
               "ledger://receipts/outc-x",
               opts("outcome-typed", outcome(%{"scorer_kind" => "gate"}))
             )
  end

  test "K11: a bare receipt (no outcome row) is refused on an outcome-typed graph" do
    assert {:refused, _} =
             LandGuard.check(@node, "ledger://receipts/tele-123", opts("outcome-typed", :none))
  end

  test "K11: a graph with no declared policy is untouched by layer 3" do
    assert :ok =
             LandGuard.check(
               "kernel-proof/node-a",
               "ledger://receipts/anything",
               opts(nil, :none)
             )

    assert :ok =
             LandGuard.check(
               "kernel-proof/node-a",
               "ledger://receipts/anything",
               opts("existence", :none)
             )
  end
end
