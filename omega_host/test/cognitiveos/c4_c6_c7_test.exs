defmodule OmegaHost.Cognitiveos.C4C6C7Test do
  @moduledoc """
  C4 [PROPOSED] — no silent branch loss: the land emergence decision
  trace has exactly one entry per branch, and every non-emerged
  branch's full record remains readable after the LAND.
  C6 [PROPOSED] — coupling propagation is recorded: availability
  alone changes no weight; only a recorded propagate + accrue moves
  weights, citing the shared provenance; a landed node refuses.
  C7 [PROPOSED] — re-superposition fidelity: the new generation's
  snapshot 0 equals the weights at the prior generation's latest
  snapshot, `supersedes` names the prior generation, and the prior
  generation's artefacts are byte-identical before and after.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Cognitiveos.{Canonical, Store}

  defp prov(id, kind \\ "receipt"),
    do: %{"hash" => Canonical.hash_raw(id), "id" => id, "kind" => kind}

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

  defp open(node \\ "g/n", graph \\ "g") do
    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, node, graph, [[node, 1]], 1, specs())

    {store, sup}
  end

  defp item(sup_id, slug, ev, num, den) do
    %{
      "evidence_id" => "ev/" <> ev,
      "target_branch_id" => sup_id <> "/" <> slug,
      "factor" => %{"num" => num, "den" => den},
      "provenance" => prov(ev),
      "kind" => "receipt",
      "note" => nil
    }
  end

  test "C4: land emergence trace covers every branch and records stay readable" do
    {store, sup} = open()
    sup_id = sup["superposition_id"]

    {:ok, store, _} =
      Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [
        item(sup_id, "land-direct", "boost", 10, 1)
      ])

    view = %{
      transitions: %{
        {"g/n", 5} => %{
          "event" => "LAND",
          "question" => nil,
          "evidence_ref" => "ledger://receipts/r"
        }
      }
    }

    {:ok, store, record} =
      Store.emerge_at_land(store, view, sup_id, %{"seq" => 5}, nil, nil, "rcpt")

    assert length(record["decision_trace"]) == 3

    assert Enum.sort(Enum.map(record["decision_trace"], & &1["branch_id"])) ==
             Enum.sort(Enum.map(sup["branches"], & &1["branch_id"]))

    assert Enum.count(record["decision_trace"], &(&1["entry_kind"] == "not_emerged")) == 2
    # Full history still readable after the LAND.
    assert length(Store.snapshots_for(store, sup_id)) == 2
    {:ok, sup_after} = Store.fetch_superposition(store, sup_id)
    assert sup_after == sup
  end

  test "C6: availability changes nothing; recorded propagation + accrual moves weights" do
    {store, sup_m} = open("g/m", "g")
    {store2, sup_n} = open_from(store, "g/n")
    store = store2
    sup_m_id = sup_m["superposition_id"]
    sup_n_id = sup_n["superposition_id"]

    # Node m accrues evidence under a shared provenance.
    shared = prov("shared-ref")

    m_item = %{
      "evidence_id" => "ev/shared-ref",
      "target_branch_id" => sup_m_id <> "/gate-review",
      "factor" => %{"num" => 3, "den" => 1},
      "provenance" => shared,
      "kind" => "receipt",
      "note" => nil
    }

    {:ok, store, _} = Store.accrue_evidence(store, %{}, sup_m_id, [["g/m", 2]], [m_item])

    # (i) No weight on n changed — availability alone is inert.
    assert Store.current_weights(store, sup_n_id) ==
             [
               {"g/n#s1/gate-review", 500_000_000},
               {"g/n#s1/hold-rework", 300_000_000},
               {"g/n#s1/land-direct", 200_000_000}
             ]

    # An uncoupled source is refused.
    view = %{coupled_sources: MapSet.new(["shared-ref"])}
    source = %{"kind" => "coupling", "ref" => "other-ref", "provenance" => shared}

    assert {:refusal, "not_coupled"} =
             Store.propagate_coupling_evidence(
               store,
               view,
               sup_n_id,
               source,
               sup_n_id <> "/land-direct",
               %{"num" => 2, "den" => 1}
             )

    # (ii) Recorded propagation, then accrual: weights move, citing the shared provenance.
    source = %{"kind" => "coupling", "ref" => "shared-ref", "provenance" => shared}

    {:ok, propagated} =
      Store.propagate_coupling_evidence(
        store,
        view,
        sup_n_id,
        source,
        sup_n_id <> "/land-direct",
        %{"num" => 2, "den" => 1}
      )

    assert propagated["kind"] == "coupling"
    {:ok, store, snap} = Store.accrue_evidence(store, %{}, sup_n_id, [["g/n", 2]], [propagated])
    assert hd(snap["batch"])["provenance"]["id"] == "shared-ref"

    assert Store.current_weights(store, sup_n_id) !=
             [
               {"g/n#s1/gate-review", 500_000_000},
               {"g/n#s1/hold-rework", 300_000_000},
               {"g/n#s1/land-direct", 200_000_000}
             ]
  end

  test "C6: a landed node refuses accrual with node_landed" do
    {store, sup} = open()
    view = %{landed_nodes: MapSet.new(["g/n"])}

    assert {:refusal, "node_landed"} =
             Store.accrue_evidence(store, view, sup["superposition_id"], [["g/n", 2]], [
               item(sup["superposition_id"], "gate-review", "x", 2, 1)
             ])
  end

  defp open_from(store, node) do
    {:ok, store, sup} = Store.open_superposition(store, %{}, node, "g", [[node, 1]], 1, specs())
    {store, sup}
  end

  test "C7: re-superposition restores the exact prior weights and branch set" do
    {store, sup} = open()
    sup_id = sup["superposition_id"]

    {:ok, store, _} =
      Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [
        item(sup_id, "gate-review", "b", 5, 4)
      ])

    gate_view = %{
      transitions: %{
        {"g/n", 4} => %{"event" => "GATE", "question" => "Proceed?", "evidence_ref" => nil}
      }
    }

    {:ok, store, _} =
      Store.emerge_at_gate(store, gate_view, sup_id, %{"seq" => 4}, nil, nil, "rcpt-gate")

    weights_at_emergence = Store.current_weights(store, sup_id)
    prior_bytes = Canonical.encode(sup)
    prior_snapshots = Store.snapshots_for(store, sup_id)

    view = %{
      transitions: %{
        {"g/n", 6} => %{
          "event" => "REPROPOSE",
          "question" => nil,
          "evidence_ref" => nil,
          "cut" => [["g/n", 6]]
        }
      }
    }

    {:ok, store, gen2} = Store.resuperpose(store, view, "g/n", %{"seq" => 6})

    assert gen2["generation"] == 2
    assert gen2["supersedes"] == sup_id
    assert gen2["superposition_id"] == "g/n#s2"
    # Branch set identical except the generation-scoped ids are the
    # prior generation's ids carried by reference (§5.4: the branch
    # set of the prior generation, cited not copied).
    assert Enum.map(gen2["branches"], & &1["label"]) == Enum.map(sup["branches"], & &1["label"])
    assert Store.current_weights(store, "g/n#s2") == weights_at_emergence

    # Prior generation: derived status and byte-identical artefacts.
    {:ok, sup_after} = Store.fetch_superposition(store, sup_id)
    assert Store.status(store, sup_after) == "resuperposed"
    assert Canonical.encode(sup_after) == prior_bytes
    assert Store.snapshots_for(store, sup_id) == prior_snapshots
  end

  test "C7: post-snapshot evidence is applied as the new generation's first batches (§5.4)" do
    {store, sup} = open()
    sup_id = sup["superposition_id"]

    view = %{
      transitions: %{
        {"g/n", 6} => %{"event" => "REPROPOSE", "question" => nil, "evidence_ref" => nil}
      }
    }

    batch = [item("g/n#s2", "gate-review", "late", 2, 1)]
    # The batch targets the prior generation's branch ids, which the
    # new generation carries by reference.
    batch = [%{hd(batch) | "target_branch_id" => sup_id <> "/gate-review"}]

    {:ok, store, gen2} =
      Store.resuperpose(store, view, "g/n", %{"seq" => 6}, [{[["g/n", 6]], batch}])

    assert gen2["generation"] == 2
    snapshots = Store.snapshots_for(store, "g/n#s2")
    assert length(snapshots) == 2
    assert List.last(snapshots)["batch"] == batch
  end

  test "C7: re-superpose refusals — no transition, no prior, landed" do
    {store, _sup} = open()
    assert {:refusal, "no_such_transition"} = Store.resuperpose(store, %{}, "g/n", %{"seq" => 6})

    view = %{
      transitions: %{
        {"g/x", 6} => %{"event" => "REPROPOSE", "question" => nil, "evidence_ref" => nil}
      }
    }

    assert {:refusal, "no_prior_superposition"} =
             Store.resuperpose(store, view, "g/x", %{"seq" => 6})

    landed_view = %{
      landed_nodes: MapSet.new(["g/n"]),
      transitions: %{
        {"g/n", 6} => %{"event" => "REPROPOSE", "question" => nil, "evidence_ref" => nil}
      }
    }

    assert {:refusal, "node_landed"} = Store.resuperpose(store, landed_view, "g/n", %{"seq" => 6})
  end
end
