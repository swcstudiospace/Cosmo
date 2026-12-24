defmodule CosmoHost.Cognitiveos.C8C9C10Test do
  @moduledoc """
  C8 [PROPOSED] — measure correctness: recomputation of C, H_micro
  and Neff_micro from a recorded snapshot's weights under §6.1
  (including the normative ln) is byte-identical, here and against
  the §10.5 numbers.
  C9 [PROPOSED] — readout is a view: computing LevelReadout twice
  yields identical output and changes no artefact's bytes.
  C10 [PROPOSED] — continuum-agnostic application: C1–C3 run
  identically over a `data-mesh/…` graph and an `event-currents/…`
  graph, with no continuum-specific type, table, or extension.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Cognitiveos.{Canonical, Kernel, Store}

  defp prov(id), do: %{"hash" => Canonical.hash_raw(id), "id" => id, "kind" => "receipt"}

  defp specs do
    [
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
  end

  defp run_graph(graph, node) do
    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, node, graph, [[node, 1]], 1, specs())

    sup_id = sup["superposition_id"]

    item = %{
      "evidence_id" => "ev/a",
      "target_branch_id" => sup_id <> "/gate-review",
      "factor" => %{"num" => 5, "den" => 4},
      "provenance" => prov("a"),
      "kind" => "receipt",
      "note" => nil
    }

    {:ok, store, _} = Store.accrue_evidence(store, %{}, sup_id, [[node, 2]], [item])

    view = %{
      transitions: %{
        {node, 4} => %{"event" => "GATE", "question" => "Proceed?", "evidence_ref" => nil}
      }
    }

    {:ok, store, record} =
      Store.emerge_at_gate(store, view, sup_id, %{"seq" => 4}, nil, nil, "rcpt")

    {store, sup, record}
  end

  test "C8: measures recompute identically, and match §10.5 on the vector weights" do
    vector = [
      {"g/n#s1/gate-review", 454_545_455},
      {"g/n#s1/hold-rework", 109_090_909},
      {"g/n#s1/land-direct", 436_363_636}
    ]

    first = Kernel.coherence_report(vector)
    second = Kernel.coherence_report(vector)
    assert first == second

    assert first == %{
             "concentration" => 454_545_455,
             "h_micro" => 875_610,
             "neff_micro" => 2_445_432,
             "branch_count" => 3
           }

    # Uniform and concentrated extremes.
    uniform = [{"a", 500_000_000}, {"b", 500_000_000}]
    assert Kernel.coherence_report(uniform)["h_micro"] == 1_000_000
    assert Kernel.coherence_report(uniform)["neff_micro"] == 2_000_000
    concentrated = [{"a", 1_000_000_000}, {"b", 0}]
    assert Kernel.coherence_report(concentrated)["h_micro"] == 0
    assert Kernel.coherence_report(concentrated)["neff_micro"] == 1_000_000
    assert Kernel.coherence_report(concentrated)["concentration"] == 1_000_000_000
  end

  test "C8: a recorded CoherenceReport in the reports cache recomputes from its snapshot" do
    {store, sup, _record} = run_graph("g", "g/n")
    sup_id = sup["superposition_id"]
    {:ok, snap} = Store.fetch_snapshot(store, sup_id, 1)
    report = Kernel.coherence_report(Kernel.weights_from_vector(snap["weights"]))
    store = Store.record_report(store, sup_id, 1, "coherence", report)
    assert [%{"report" => stored}] = Store.reports(store)
    {:ok, snap2} = Store.fetch_snapshot(store, sup_id, 1)
    assert Kernel.coherence_report(Kernel.weights_from_vector(snap2["weights"])) == stored
  end

  test "C9: LevelReadout twice is identical and writes nothing" do
    {store, sup, _record} = run_graph("g", "g/n")
    sup_id = sup["superposition_id"]

    snapshots =
      Enum.map(Store.snapshots_for(store, sup_id), fn snap ->
        %{
          "snapshot_seq" => snap["snapshot_seq"],
          "weights" => Kernel.weights_from_vector(snap["weights"]),
          "cut" => snap["cut"]
        }
      end)

    before =
      Canonical.encode(Store.snapshots_for(store, sup_id)) <>
        Canonical.encode(Store.emergences(store))

    first = Kernel.level_readout(snapshots, "g/n")
    second = Kernel.level_readout(snapshots, "g/n")
    assert first == second

    after_bytes =
      Canonical.encode(Store.snapshots_for(store, sup_id)) <>
        Canonical.encode(Store.emergences(store))

    assert after_bytes == before
    # No emergence record cites a readout: the record shape has no such field.
    for record <- Store.emergences(store) do
      refute Map.has_key?(record, "level")
      refute Map.has_key?(record, "readout")
    end
  end

  test "C9/C6.2: sustained multiplicity reads delta; sustained convergence reads omega" do
    node = "g/n"

    multi =
      for seq <- 0..4,
          do: %{
            "snapshot_seq" => seq,
            "weights" => [{"a", 400_000_000}, {"b", 300_000_000}, {"c", 300_000_000}],
            "cut" => [[node, seq + 1]]
          }

    readout = Kernel.level_readout(multi, node)
    assert readout["sustain_mult"] == true
    assert readout["level"] == "delta"

    conv =
      for seq <- 0..4,
          do: %{
            "snapshot_seq" => seq,
            "weights" => [{"a", 950_000_000}, {"b", 50_000_000}],
            "cut" => [[node, seq + 1]]
          }

    readout = Kernel.level_readout(conv, node)
    assert readout["sustain_conv"] == true
    assert readout["level"] == "omega"

    # A single snapshot at 0.95 concentration is delta, never omega (§6.2 rule 4).
    single = [
      %{
        "snapshot_seq" => 0,
        "weights" => [{"a", 950_000_000}, {"b", 50_000_000}],
        "cut" => [[node, 1]]
      }
    ]

    assert Kernel.level_readout(single, node)["level"] == "delta"
    # Too few distinct transitions: sustainment fails even with 5 snapshots.
    flat =
      for seq <- 0..4,
          do: %{
            "snapshot_seq" => seq,
            "weights" => [{"a", 400_000_000}, {"b", 300_000_000}, {"c", 300_000_000}],
            "cut" => [[node, 1]]
          }

    assert Kernel.level_readout(flat, node)["sustain_mult"] == false
  end

  test "C10: identical mechanics over data-mesh and event-currents graphs" do
    {store_a, _sup_a, record_a} = run_graph("data-mesh/core", "data-mesh/core/n")
    {store_b, _sup_b, record_b} = run_graph("event-currents/core", "event-currents/core/n")

    # Same operations, same resulting weights and emerged branch shape;
    # only the graph/node-scoped ids differ.
    assert record_a["weights_at_emergence"] |> Enum.map(& &1["weight"]) ==
             record_b["weights_at_emergence"] |> Enum.map(& &1["weight"])

    assert record_a["emerged_state"] == "gated"
    assert record_b["emerged_state"] == "gated"

    assert length(Store.snapshots_for(store_a, record_a["superposition_id"])) ==
             length(Store.snapshots_for(store_b, record_b["superposition_id"]))
  end
end
