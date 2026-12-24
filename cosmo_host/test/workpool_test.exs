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

  test "manifest validation refuses ids that break flow subjects" do
    for bad <- ["a b", "a\tb", "a\n", "a.b", "a/b", "a*"] do
      assert {:error, _} =
               Workpool.validate_manifest(%{manifest([unit()]) | "pool_id" => bad}),
             "pool_id #{inspect(bad)}"

      assert {:error, _} =
               Workpool.validate_manifest(manifest([%{unit() | "suffix" => bad}])),
             "suffix #{inspect(bad)}"
    end
  end

  test "manifest validation refuses an unknown ceiling and repeated suffixes" do
    assert {:error, why} = Workpool.validate_manifest(manifest([unit("high")], "lowest"))
    assert why =~ "risk_ceiling"
    assert {:error, _} = Workpool.validate_manifest(manifest([unit(), unit()]))

    nameless = Map.delete(unit(), "suffix")
    assert {:error, why} = Workpool.validate_manifest(manifest([nameless, nameless]))
    assert why =~ "needs a suffix"
  end

  defmodule Deps do
    # Harness, Swarm, Driver and Ledger in one. The test process holds the
    # receipts; a unit titled "fail" cannot be dispatched.
    def propose(_graph, _node, _title, _owner), do: {:ok, %{}}

    def dispatch(%{"title" => "fail"}, _correlation, _prefix),
      do: {:error, {:exec_failed, "boom"}}

    def dispatch(unit, _correlation, prefix) do
      send(self(), {:dispatched, unit["suffix"]})
      {:ok, %{"task_id" => prefix <> "-" <> unit["suffix"]}}
    end

    def seed_receipt(_id, tool, _outcome, detail, correlation) do
      receipt = %{"tool" => tool, "detail" => detail, "correlation_id" => correlation}
      Process.put(:receipts, [receipt | Process.get(:receipts, [])])
      {:ok, %{}}
    end

    def receipts_for_correlation(correlation, _limit),
      do: {:ok, Enum.filter(Process.get(:receipts, []), &(&1["correlation_id"] == correlation))}

    def task_status(_correlation, _task), do: :none
  end

  @deps [harness: Deps, swarm: Deps, driver: Deps, ledger: Deps]

  test "a partly failed open names the failed units and a retry dispatches only those" do
    units = [unit(), %{unit() | "suffix" => "docs", "title" => "fail"}]

    assert {:ok, %{"failed" => ["docs"]}} = Workpool.open_pool(manifest(units), @deps)
    assert_received {:dispatched, "impl"}

    units = [unit(), %{unit() | "suffix" => "docs"}]

    assert {:ok, %{"failed" => [], "bindings" => bindings}} =
             Workpool.open_pool(manifest(units), @deps)

    assert_received {:dispatched, "docs"}
    refute_received {:dispatched, "impl"}
    assert [%{"task_id" => "TEST-impl", "already_dispatched" => true}, _] = bindings
  end

  test "an unreadable binding receipt holds back only the unit it names" do
    pool = manifest([unit()])["pool_id"]
    units = [unit(), %{unit() | "suffix" => "docs"}]
    Deps.seed_receipt("a", "workpool.dispatch", "dispatched", "node_id=#{pool}/impl", pool)
    Deps.seed_receipt("b", "workpool.dispatch", "dispatched", "{not json", pool)

    assert {:ok, %{"failed" => ["impl"]}} = Workpool.open_pool(manifest(units), @deps)
    assert_received {:dispatched, "docs"}
    refute_received {:dispatched, "impl"}
  end

  test "a text binding receipt is still read, and cannot forge a task id" do
    pool = manifest([unit()])["pool_id"]
    units = [unit(), %{unit() | "suffix" => "docs"}]

    for {suffix, task} <- [{"impl", "TEST-impl"}, {"docs", "OTHER-1 correlation=x-docs"}] do
      detail = "node_id=#{pool}/#{suffix} task_id=#{task} correlation=#{pool}"
      Deps.seed_receipt(suffix, "workpool.dispatch", "dispatched", detail, pool)
    end

    assert {:ok, %{"failed" => ["docs"], "bindings" => [impl, _]}} =
             Workpool.open_pool(manifest(units), @deps)

    assert %{"task_id" => "TEST-impl", "already_dispatched" => true} = impl
    refute_received {:dispatched, _}
  end

  test "a prefix or correlation id that could forge fields is refused" do
    for field <- ["prefix", "correlation_id"] do
      forged = Map.put(manifest([unit()]), field, "victim correlation=x")
      assert {:error, why} = Workpool.validate_manifest(forged)
      assert why =~ field
    end
  end

  test "an open in which every unit failed is an error" do
    assert {:error, why} = Workpool.open_pool(manifest([%{unit() | "title" => "fail"}]), @deps)

    assert why =~ "no unit was opened"
  end

  test "releasing an unknown task is an error" do
    binding = %{"task_id" => "TEST-nope", "node_id" => "pool/nope", "unit" => "nope"}

    assert {:error, why} = Workpool.release(manifest([unit()]), binding, "retry", @deps)
    assert why =~ "not found"
  end

  test "node and task ids follow the design's naming" do
    m = manifest([unit()])
    assert Workpool.node_id(m, unit()) == "muse-harness-test-20261223/impl"
    assert Workpool.task_id(m, unit()) == "TEST-impl"
  end
end
