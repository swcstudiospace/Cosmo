defmodule CosmoHost.Cognitiveos.SpecGapsStoreTest do
  @moduledoc """
  One test per store/tables row of the phase 224 gap map (SPEC 1.0.0).
  The plane is disabled here, so table behaviour is checked through the
  pure row builders and decisions.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Cognitiveos
  alias CosmoHost.Cognitiveos.{Canonical, Kernel, Store, Tables}

  @sup_id "g/n#s1"
  @gate @sup_id <> "/gate-review"
  @land @sup_id <> "/land-direct"

  defp spec(slug, state, seed),
    do: %{"slug" => slug, "candidate_state" => state, "label" => slug, "seed_weight" => seed}

  defp open(specs),
    do: Store.open_superposition(Store.new(), %{}, "g/n", "g", [["g/n", 1]], 1, specs)

  defp opened do
    {:ok, store, _sup} =
      open([spec("gate-review", "gated", 3), spec("land-direct", "landed", 7)])

    store
  end

  defp gate_view,
    do: %{transitions: %{{"g/n", 4} => %{"event" => "GATE", "question" => "Q?"}}}

  defp land_view do
    %{
      transitions: %{
        {"g/n", 5} => %{"event" => "LAND", "evidence_ref" => "ledger://receipts/r-land"}
      }
    }
  end

  test "G02: a candidate state outside the five kernel states is refused" do
    assert {:refusal, "unknown_candidate_state"} =
             open([spec("a", "gated", 1), spec("b", "shipped", 1)])
  end

  test "G02: a 1-branch and a 10-branch open are refused" do
    assert {:refusal, "branch_count"} = open([spec("a", "gated", 1)])
    assert {:refusal, "branch_count"} = open(for i <- 1..10, do: spec("b#{i}", "gated", 1))
  end

  test "G14: propagating a degenerate factor is refused" do
    view = %{coupled_sources: MapSet.new(["src"])}
    source = %{"kind" => "coupling", "ref" => "src", "provenance" => %{"id" => "src"}}

    for factor <- [%{"num" => 1, "den" => 1}, %{"num" => 0, "den" => 2}] do
      assert {:refusal, "degenerate_factor"} =
               Store.propagate_coupling_evidence(opened(), view, @sup_id, source, @gate, factor)
    end
  end

  test "G35: LAND emergence of an unrecorded superposition is superposition_not_recorded" do
    assert {:refusal, "superposition_not_recorded"} =
             Store.emerge_at_land(opened(), land_view(), "g/n#s9", %{"seq" => 5}, nil, nil, "r")
  end

  test "G16/G18: designated gate emergence reasons and receipt detail match the twin" do
    {:ok, store, record} =
      Store.emerge_at_gate(opened(), gate_view(), @sup_id, %{"seq" => 4}, @gate, nil, "r")

    reasons = Map.new(record["decision_trace"], &{&1["branch_id"], &1["reason"]})

    assert reasons == %{
             @gate => "designated by driver; argmax was branch " <> @land,
             @land => "designated branch was " <> @gate
           }

    {:ok, receipt} = Store.fetch_receipt(store, "r")

    assert receipt["detail"] ==
             "superposition_id=g/n#s1;emerged_branch_id=g/n#s1/gate-review;" <>
               "transition_seq=4;emergence_id=g/n@4:emerge:gate"
  end

  test "G16: LAND receipt detail ends with the evidence ref" do
    {:ok, store, _record} =
      Store.emerge_at_land(opened(), land_view(), @sup_id, %{"seq" => 5}, nil, nil, "r")

    {:ok, receipt} = Store.fetch_receipt(store, "r")

    assert receipt["detail"] ==
             "superposition_id=g/n#s1;emerged_branch_id=g/n#s1/land-direct;" <>
               "transition_seq=5;emergence_id=g/n@5:emerge:land;" <>
               "evidence_ref=ledger://receipts/r-land"
  end

  test "G23/G24: re-superposition stamps the REPROPOSE cut and records the restored trace" do
    view = %{transitions: %{{"g/n", 6} => %{"event" => "REPROPOSE", "cut" => [["g/n", 6]]}}}
    {:ok, store, sup} = Store.resuperpose(opened(), view, "g/n", %{"seq" => 6})

    {:ok, snap} = Store.fetch_snapshot(store, sup["superposition_id"], 0)
    assert snap["cut"] == [["g/n", 6]]

    assert [%{"snapshot_seq" => 0, "report_kind" => "restored_trace"} = row] =
             Store.reports(store)

    assert row["superposition_id"] == "g/n#s2"

    assert row["report"] ==
             Enum.map([{@gate, 300_000_000}, {@land, 700_000_000}], fn {branch_id, weight} ->
               %{
                 "branch_id" => branch_id,
                 "entry_kind" => "restored",
                 "weight_at_emergence" => weight,
                 "reason" => "restored from g/n#s1"
               }
             end)
  end

  test "G36: reports by id equal the pure Kernel results and write nothing" do
    store = opened()
    {:ok, snap} = Store.fetch_snapshot(store, @sup_id, 0)
    weights = Kernel.weights_from_vector(snap["weights"])

    assert Cognitiveos.coherence_report(store, @sup_id, 0) ==
             {:ok, Kernel.coherence_report(weights)}

    assert Cognitiveos.level_readout(store, @sup_id) ==
             {:ok, Kernel.level_readout([%{snap | "weights" => weights}], "g/n")}

    assert {:refusal, "superposition_not_found"} = Cognitiveos.level_readout(store, "g/n#s9")

    assert {:refusal, "superposition_not_found"} =
             Cognitiveos.coherence_report(store, "g/n#s9", 0)

    assert {:refusal, "snapshot_not_found"} = Cognitiveos.coherence_report(store, @sup_id, 1)
  end

  test "G30: table rows carry exactly the SPEC §8.1 columns" do
    store = opened()
    {:ok, sup} = Store.fetch_superposition(store, @sup_id)

    assert sup |> Tables.superposition_row() |> Map.keys() |> Enum.sort() ==
             ~w(branches_json generation graph_id node_id opened_at_cut_json opened_seq
                superposition_id supersedes)

    {:ok, snap} = Store.fetch_snapshot(store, @sup_id, 0)

    assert snap |> Tables.snapshot_row() |> Map.keys() |> Enum.sort() ==
             ~w(batch_json cut_json snapshot_seq superposition_id weights_json)

    {:ok, _store, record} =
      Store.emerge_at_gate(store, gate_view(), @sup_id, %{"seq" => 4}, @gate, nil, "r")

    assert record |> Tables.emergence_row() |> Map.keys() |> Enum.sort() ==
             ~w(decision_trace_json emerged_branch_id emerged_state emergence_id
                emergence_receipt_id evidence_ref graph_id kind node_id question
                spacetime_collapse_id superposition_id transition_seq weights_json)

    report = %{
      "superposition_id" => @sup_id,
      "snapshot_seq" => 0,
      "report_kind" => "coherence",
      "report" => %{}
    }

    assert report |> Tables.report_row() |> Map.keys() |> Enum.sort() ==
             ~w(report_json report_kind snapshot_seq superposition_id)

    assert Tables.report_row(report)["report_json"] == Canonical.encode(%{})
  end

  test "G31: a stored emergence id is a duplicate" do
    assert Tables.emergence_absent({:ok, []}) == :ok

    assert Tables.emergence_absent({:ok, [["g/n@4:emerge:gate"]]}) ==
             {:error, "duplicate_emergence"}

    assert Tables.emergence_absent({:error, :down}) == {:error, :down}
  end
end
