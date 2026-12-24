defmodule CosmoHost.WorkpoolTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Workpool

  test "the state mapping covers all fourteen Swarm states (design §3.4)" do
    expected = %{
      "CREATED" => {"proposed", nil},
      "VALIDATED" => {"proposed", nil},
      "PLANNED" => {"proposed", nil},
      "CLAIMED" => {"active", "ACTIVATE"},
      "IN_PROGRESS" => {"active", "ACTIVATE"},
      "IN_REVIEW" => {"active", nil},
      "APPROVED" => {"active", nil},
      "DONE" => {"landed", "LAND"},
      "BLOCKED" => {"held", "BLOCK"},
      "CHANGES_REQUESTED" => {"held", "HOLD"},
      "ESCALATED" => {"gated", "GATE"},
      "FAILED" => {"held", "HOLD"},
      "RETRY" => {"held", nil},
      "CANCELLED" => {"held", nil}
    }

    assert map_size(expected) == 14

    for {swarm_state, mapping} <- expected do
      assert Workpool.state_map(swarm_state) == mapping,
             "state_map(#{swarm_state}) diverged from design §3.4"
    end

    # landed is reachable from exactly one Swarm state, and no
    # mapping makes a failure terminal.
    landed_from = for {s, {k, _}} <- expected, k == "landed", do: s
    assert landed_from == ["DONE"]
  end

  test "an unmapped swarm state raises — a non-convergent shape is surfaced, not guessed" do
    assert_raise ArgumentError, fn -> Workpool.state_map("SOMEWHERE_ELSE") end
  end

  defp manifest(units, ceiling \\ "low") do
    %{
      "manifest_version" => "1.0.0",
      "pool_id" => "muse-harness-test-20261223",
      "correlation_id" => "muse-harness-test-20261223",
      "prefix" => "TEST",
      "risk_ceiling" => ceiling,
      "units" => units
    }
  end

  defp unit(risk \\ "low") do
    %{
      "suffix" => "impl",
      "capability" => "code.backend",
      "agent_id" => "A05",
      "title" => "a unit",
      "risk_class" => risk,
      "acceptance" => ["done"]
    }
  end

  test "manifest validation: identity, units, risk ceiling" do
    assert {:ok, _} = Workpool.validate_manifest(manifest([unit()]))
    assert {:error, _} = Workpool.validate_manifest(manifest([]))
    assert {:error, why} = Workpool.validate_manifest(manifest([unit("high")], "low"))
    assert why =~ "exceeds pool ceiling"
    assert {:error, _} = Workpool.validate_manifest(%{"manifest_version" => "9.9.9"})
    assert {:error, _} = Workpool.validate_manifest("not a manifest")
  end

  test "node and task ids follow the design's naming" do
    m = manifest([unit()])
    assert Workpool.node_id(m, unit()) == "muse-harness-test-20261223/impl"
    assert Workpool.task_id(m, unit()) == "TEST-impl"
  end
end
