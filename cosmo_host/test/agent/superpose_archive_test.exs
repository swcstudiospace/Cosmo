defmodule CosmoHost.Agent.Tools.Superpose.ArchiveTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Tools.Superpose.Archive

  defp run(overrides \\ []) do
    Map.merge(
      %{
        run_id: "testrun",
        graph_id: "superpose-testrun",
        task: "decide the thing",
        at: "2026-12-29T00:00:00.000Z",
        session_id: "agt-test",
        principal: "operator",
        outcome: "collapsed",
        basis: "sole_above_truth_floor",
        decided_by: nil,
        winner: 1,
        judge_recommendation: 1,
        question: nil,
        beauty_rework: false,
        branches: [
          %{
            n: 1,
            lens: "direct",
            status: :answered,
            failure: nil,
            excerpt: "the winning text",
            digest: digest("the winning text"),
            scores: %{
              truth: 95,
              beauty: 80,
              power: 70,
              veto: false,
              power_veto: false,
              beauty_veto: false,
              reason: "sound"
            }
          },
          %{
            n: 2,
            lens: "robust",
            status: :answered,
            failure: nil,
            excerpt: "an invented text",
            digest: digest("an invented text"),
            scores: %{
              truth: 20,
              beauty: 90,
              power: 90,
              veto: true,
              power_veto: false,
              beauty_veto: false,
              reason: "invented"
            }
          }
        ]
      },
      Map.new(overrides)
    )
  end

  defp digest(text) do
    Base.encode16(:crypto.hash(:sha256, text), case: :lower)
  end

  defp seams(overrides \\ %{}) do
    test = self()

    base = %{
      seed_receipt: fn id, _tool, outcome, detail, _correlation ->
        send(test, {:seeded, id, outcome, detail})
        {:ok, %{"receipt" => id, "resolves" => true}}
      end,
      register_graph: fn _graph, _title, _session -> :ok end,
      transition: fn node, event ->
        send(test, {:drove, node, event})
        {:ok, %{"to" => "active"}}
      end,
      fetch_receipt: fn _id -> :none end,
      fetch_snapshot_row: fn _node -> :none end
    }

    previous = Application.fetch_env(:cosmo_host, :superpose_archive_seams)
    Application.put_env(:cosmo_host, :superpose_archive_seams, Map.merge(base, overrides))

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :superpose_archive_seams, old)
        :error -> Application.delete_env(:cosmo_host, :superpose_archive_seams)
      end
    end)
  end

  test "with the ledger disabled the run is reported unrecorded, never raised" do
    # No seams: the test env runs with the continuum ledger disabled.
    assert %{receipt: {:error, :ledger_disabled}, nodes: :skipped} =
             Archive.record_run(run())
  end

  test "the receipt archives survivors' excerpts and only digests for vetoed branches" do
    seams()

    assert %{receipt: {:ok, "superpose-testrun"}, nodes: nodes} = Archive.record_run(run())
    assert is_list(nodes)

    assert_received {:seeded, "superpose-testrun", "collapsed", detail_json}
    detail = Jason.decode!(detail_json)
    assert detail["kind"] == "superposition"
    assert detail["winner"] == 1

    by_n = Map.new(detail["branches"], &{&1["n"], &1})
    assert by_n[1]["excerpt"] == "the winning text"
    assert by_n[1]["status"] == "answered"
    refute Map.has_key?(by_n[2], "excerpt")

    assert by_n[2]["digest"] ==
             Base.encode16(:crypto.hash(:sha256, "an invented text"), case: :lower)

    assert by_n[2]["veto"] == true
    assert by_n[2]["truth"] == 20
  end

  test "a decision on a power-vetoed branch is refused and drives nothing" do
    seams()

    record = %{
      "winner" => nil,
      "branches" => [
        %{"n" => 1, "lens" => "direct", "status" => "vetoed", "power_veto" => true}
      ]
    }

    assert {:error, :power_vetoed} =
             Archive.record_decision("superpose-testrun", record, 1, nil, "agt-test")

    refute_received {:drove, _, _}
    refute_received {:seeded, _, _, _}
  end

  test "a failed graph registration keeps the receipt and skips node driving" do
    seams(%{register_graph: fn _graph, _title, _session -> {:error, :no_graph} end})

    assert %{receipt: {:ok, "superpose-testrun"}, nodes: :skipped} = Archive.record_run(run())
    refute_received {:drove, _, _}
  end

  test "an {:ok, _} registration shape still drives the branches" do
    seams(%{register_graph: fn _graph, _title, _session -> {:ok, %{}} end})

    assert %{receipt: {:ok, "superpose-testrun"}, nodes: nodes} = Archive.record_run(run())
    assert is_list(nodes)
    assert_received {:drove, "superpose-testrun/branch-1", %{"type" => "ACTIVATE"}}
  end

  test "a decision is refused when the chosen branch's node cannot be read back" do
    seams()

    record = %{
      "winner" => nil,
      "branches" => [
        %{"n" => 1, "lens" => "direct", "status" => "answered", "truth" => 95, "excerpt" => "x"},
        %{"n" => 2, "lens" => "robust", "status" => "answered", "truth" => 94, "excerpt" => "y"}
      ]
    }

    # The default snapshot seam answers :none for every node: the
    # receipt exists but its nodes do not, so no decision is recorded.
    assert {:error, :nodes_unreadable} =
             Archive.record_decision("superpose-testrun", record, 1, "Ove", "agt-test")

    refute_received {:seeded, _, _, _}
    refute_received {:drove, _, _}
  end

  test "a raising seam is returned as a recording failure, never raised" do
    seams(%{
      seed_receipt: fn _id, _tool, _outcome, _detail, _correlation -> raise "ledger down" end
    })

    assert %{receipt: {:error, {:seam_raised, %RuntimeError{}}}, nodes: :skipped} =
             Archive.record_run(run())
  end

  test "a decision whose receipt cannot be seeded drives no node" do
    seams(%{
      # The branch nodes exist, so the refusal under test is the seeding one.
      fetch_snapshot_row: fn _node -> {:ok, {"gated", %{}}} end,
      seed_receipt: fn id, _tool, _outcome, _detail, _correlation ->
        if String.contains?(id, "-decision-") do
          {:error, :no_seed}
        else
          {:ok, %{"receipt" => id, "resolves" => true}}
        end
      end
    })

    record = %{
      "winner" => nil,
      "branches" => [
        %{"n" => 1, "lens" => "direct", "status" => "answered", "truth" => 95, "excerpt" => "x"},
        %{"n" => 2, "lens" => "robust", "status" => "answered", "truth" => 94, "excerpt" => "y"}
      ]
    }

    assert {:error, :no_seed} =
             Archive.record_decision("superpose-testrun", record, 1, "Ove", "agt-test")

    refute_received {:drove, _, _}
  end

  test "a decision on a run with a landed branch is refused before any write" do
    seams(%{fetch_snapshot_row: fn _node -> {:ok, {"landed", %{}}} end})

    record = %{
      "winner" => nil,
      "branches" => [
        %{"n" => 1, "lens" => "direct", "status" => "answered", "truth" => 95, "excerpt" => "x"},
        %{"n" => 2, "lens" => "robust", "status" => "answered", "truth" => 94, "excerpt" => "y"}
      ]
    }

    assert {:error, :already_decided} =
             Archive.record_decision("superpose-testrun", record, 2, "Ove", "agt-test")

    refute_received {:drove, _, _}
    refute_received {:seeded, _, _, _}
  end

  test "a chosen branch held from its gate is landed through the gate" do
    test_pid = self()
    {:ok, states} = Elixir.Agent.start_link(fn -> %{"superpose-testrun/branch-1" => "held"} end)

    seams(%{
      fetch_snapshot_row: fn node ->
        case Elixir.Agent.get(states, & &1[node]) do
          nil -> :none
          state -> {:ok, {state, %{}}}
        end
      end,
      transition: fn node, event ->
        send(test_pid, {:drove, node, event})

        to =
          Elixir.Agent.get_and_update(states, fn current ->
            next =
              case {current[node], event["type"]} do
                {"held", "RESUME"} -> "gated"
                {"gated", "GATE_APPROVE"} -> "active"
                {_state, "LAND"} -> "landed"
                {state, _type} -> state
              end

            {next, Map.put(current, node, next)}
          end)

        {:ok, %{"to" => to}}
      end
    })

    record = %{
      "winner" => nil,
      "branches" => [
        %{"n" => 1, "lens" => "direct", "status" => "answered", "truth" => 95, "excerpt" => "x"}
      ]
    }

    # RESUME returns the node to the phase it was held FROM — here the
    # gate — so the landing must approve through that gate, not drive
    # LAND at a gated node.
    assert {:ok, %{receipt: {:ok, _id}, chosen_state: "landed"}} =
             Archive.record_decision("superpose-testrun", record, 1, "Ove", "agt-test")

    assert_received {:drove, "superpose-testrun/branch-1", %{"type" => "RESUME"}}
    assert_received {:drove, "superpose-testrun/branch-1", %{"type" => "GATE_APPROVE"}}
    assert_received {:drove, "superpose-testrun/branch-1", %{"type" => "LAND"}}
  end

  test "fetch_run answers from the receipt the seam returns" do
    detail = %{"kind" => "superposition", "winner" => nil, "branches" => []}

    seams(%{
      fetch_receipt: fn
        "superpose-testrun" -> {:ok, %{"detail" => Jason.encode!(detail)}}
        _ -> :none
      end
    })

    assert {:ok, ^detail} = Archive.fetch_run("superpose-testrun")
    assert :none = Archive.fetch_run("superpose-other")
  end
end
