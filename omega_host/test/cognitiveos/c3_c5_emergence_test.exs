defmodule OmegaHost.Cognitiveos.C3C5EmergenceTest do
  @moduledoc """
  C3 [PROPOSED] — emergence only at gates and LAND: every emergence
  record is keyed to a real GATE/LAND transition of the same node,
  question/evidence_ref verbatim, emerged_state consistent.
  C5 [PROPOSED] — land emergence guard: the driver-layer current +
  settled requirement (§5.3(b)) refuses stale/unsettled
  superpositions; the evidence ref form check refuses non-canonical
  refs. Also covers the §2.3 Spacetime citation seam (nullable
  citation; ids carried verbatim when supplied).
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Cognitiveos.{Canonical, Store}

  defp prov(id), do: %{"hash" => Canonical.hash_raw(id), "id" => id, "kind" => "receipt"}

  defp open do
    specs = [
      %{
        "slug" => "gate-review",
        "candidate_state" => "gated",
        "label" => "Gate review path",
        "seed_weight" => 5
      },
      %{
        "slug" => "hold-rework",
        "candidate_state" => "held",
        "label" => "Hold for rework",
        "seed_weight" => 3
      },
      %{
        "slug" => "land-direct",
        "candidate_state" => "landed",
        "label" => "Direct landing path",
        "seed_weight" => 2
      }
    ]

    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, "g/n", "g", [["g/n", 1]], 1, specs)

    {store, sup}
  end

  defp boost_land(store, sup_id) do
    item = %{
      "evidence_id" => "ev/boost",
      "target_branch_id" => sup_id <> "/land-direct",
      "factor" => %{"num" => 10, "den" => 1},
      "provenance" => prov("boost"),
      "kind" => "receipt",
      "note" => nil
    }

    {:ok, store, _} = Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [item])
    store
  end

  defp gate_view do
    %{
      transitions: %{
        {"g/n", 4} => %{"event" => "GATE", "question" => "Proceed?", "evidence_ref" => nil}
      }
    }
  end

  defp land_view(extra \\ %{}) do
    Map.merge(
      %{
        transitions: %{
          {"g/n", 5} => %{
            "event" => "LAND",
            "question" => nil,
            "evidence_ref" => "ledger://receipts/r-land"
          }
        }
      },
      extra
    )
  end

  test "C3: gate emergence is keyed to the GATE transition, question verbatim" do
    {store, sup} = open()

    {:ok, store, record} =
      Store.emerge_at_gate(
        store,
        gate_view(),
        sup["superposition_id"],
        %{"seq" => 4},
        nil,
        nil,
        "rcpt-gate"
      )

    assert record["emergence_id"] == "g/n@4:emerge:gate"
    assert record["question"] == "Proceed?"
    assert record["evidence_ref"] == nil
    assert record["emerged_state"] == "gated"
    assert record["spacetime_collapse_id"] == nil
    assert record["spacetime_assembly_id"] == nil
    assert Store.status(store, sup) == "gate_emerged"
  end

  test "C3: no emergence without a real transition of the matching kind" do
    {store, sup} = open()

    assert {:refusal, "no_such_transition"} =
             Store.emerge_at_gate(
               store,
               %{},
               sup["superposition_id"],
               %{"seq" => 4},
               nil,
               nil,
               "r"
             )

    # A LAND transition does not authorise a gate emergence.
    assert {:refusal, "no_such_transition"} =
             Store.emerge_at_gate(
               store,
               land_view(),
               sup["superposition_id"],
               %{"seq" => 5},
               nil,
               nil,
               "r"
             )

    assert Store.emergences(store) == []
  end

  test "C3: emerging a branch whose candidate_state mismatches is refused" do
    {store, sup} = open()
    # Designate the landed branch at a gate.
    assert {:refusal, "candidate_state_mismatch"} =
             Store.emerge_at_gate(
               store,
               gate_view(),
               sup["superposition_id"],
               %{"seq" => 4},
               sup["superposition_id"] <> "/land-direct",
               nil,
               "r"
             )
  end

  test "C3: a designated gate emergence records entry_kind designated" do
    specs = [
      %{"slug" => "gated-a", "candidate_state" => "gated", "label" => "A", "seed_weight" => 1},
      %{"slug" => "gated-b", "candidate_state" => "gated", "label" => "B", "seed_weight" => 9}
    ]

    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, "g/n", "g", [["g/n", 1]], 1, specs)

    designated = sup["superposition_id"] <> "/gated-a"

    {:ok, _store, record} =
      Store.emerge_at_gate(
        store,
        gate_view(),
        sup["superposition_id"],
        %{"seq" => 4},
        designated,
        nil,
        "r"
      )

    assert record["emerged_branch_id"] == designated
    entry = Enum.find(record["decision_trace"], &(&1["branch_id"] == designated))
    assert entry["entry_kind"] == "designated"
  end

  test "C3: a duplicate emergence id is refused" do
    {store, sup} = open()

    {:ok, store, _} =
      Store.emerge_at_gate(
        store,
        gate_view(),
        sup["superposition_id"],
        %{"seq" => 4},
        nil,
        nil,
        "r"
      )

    assert {:refusal, "duplicate_emergence"} =
             Store.emerge_at_gate(
               store,
               gate_view(),
               sup["superposition_id"],
               %{"seq" => 4},
               nil,
               nil,
               "r2"
             )
  end

  test "C5: land emergence succeeds when current and settled, citing spacetime when present" do
    {store, sup} = open()
    store = boost_land(store, sup["superposition_id"])
    spacetime = %{"collapse_id" => "g/n@5:land", "assembly_id" => "sha256:abc"}

    {:ok, store, record} =
      Store.emerge_at_land(
        store,
        land_view(),
        sup["superposition_id"],
        %{"seq" => 5},
        nil,
        spacetime,
        "rcpt-land"
      )

    assert record["kind"] == "land"
    assert record["emerged_branch_id"] == sup["superposition_id"] <> "/land-direct"
    assert record["emerged_state"] == "landed"
    assert record["evidence_ref"] == "ledger://receipts/r-land"
    assert record["question"] == nil
    assert record["spacetime_collapse_id"] == "g/n@5:land"
    assert record["spacetime_assembly_id"] == "sha256:abc"
    assert Store.status(store, sup) == "land_emerged"
    {:ok, receipt} = Store.fetch_receipt(store, "rcpt-land")
    assert receipt["tool"] == "cognitiveos.emergence"
    assert receipt["outcome"] == "land"
  end

  test "C5: stale superposition refuses the LAND emergence (driver-layer rule)" do
    {store, sup} = open()
    store = boost_land(store, sup["superposition_id"])

    assert {:refusal, "stale_superposition"} =
             Store.emerge_at_land(
               store,
               land_view(%{current: false}),
               sup["superposition_id"],
               %{"seq" => 5},
               nil,
               nil,
               "r"
             )

    assert Store.emergences(store) == []
  end

  test "C5: unsettled superposition refuses the LAND emergence" do
    {store, sup} = open()
    store = boost_land(store, sup["superposition_id"])

    assert {:refusal, "unsettled_superposition"} =
             Store.emerge_at_land(
               store,
               land_view(%{settled: false}),
               sup["superposition_id"],
               %{"seq" => 5},
               nil,
               nil,
               "r"
             )
  end

  test "C5: a non-canonical evidence ref is refused on form" do
    {store, sup} = open()

    view = %{
      transitions: %{
        {"g/n", 5} => %{"event" => "LAND", "question" => nil, "evidence_ref" => "receipts/r-land"}
      }
    }

    assert {:refusal, "bad_evidence_ref"} =
             Store.emerge_at_land(
               store,
               view,
               sup["superposition_id"],
               %{"seq" => 5},
               nil,
               nil,
               "r"
             )
  end

  test "a land-emerged superposition is closed to accrual and further emergence (I8)" do
    {store, sup} = open()
    store = boost_land(store, sup["superposition_id"])

    {:ok, store, _} =
      Store.emerge_at_land(
        store,
        land_view(),
        sup["superposition_id"],
        %{"seq" => 5},
        nil,
        nil,
        "rcpt-land"
      )

    item = %{
      "evidence_id" => "ev/late",
      "target_branch_id" => sup["superposition_id"] <> "/gate-review",
      "factor" => %{"num" => 2, "den" => 1},
      "provenance" => prov("late"),
      "kind" => "receipt",
      "note" => nil
    }

    assert {:refusal, "superposition_closed"} =
             Store.accrue_evidence(store, %{}, sup["superposition_id"], [["g/n", 6]], [item])
  end
end
