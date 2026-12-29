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
