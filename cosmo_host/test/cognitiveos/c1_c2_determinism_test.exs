defmodule CosmoHost.Cognitiveos.C1C2DeterminismTest do
  @moduledoc """
  C1 [PROPOSED] — update determinism: replaying snapshot 0 and every
  accrual batch in recorded order through §4.1 reproduces every
  recorded snapshot byte-identically.
  C2 [PROPOSED] — normalisation and provenance totality: every
  snapshot sums to exactly SCALE; every evidence item carries
  exactly one provenance that resolves at its accrual cut; no branch
  appears that was absent from snapshot 0. Plus the §9 opening and
  accrual refusals.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Cognitiveos.{Canonical, Kernel, Store}

  defp prov(id), do: %{"hash" => Canonical.hash_raw(id), "id" => id, "kind" => "receipt"}

  defp open(node, graph) do
    sup_id = Store.superposition_id(node, 1)

    batch_specs = [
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
      Store.open_superposition(Store.new(), %{}, node, graph, [[node, 1]], 1, batch_specs)

    {store, sup, sup_id}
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

  test "C1: replay of snapshot 0 + batches reproduces every recorded snapshot" do
    {store, _sup, sup_id} = open("g/n", "g")

    batches = [
      [item(sup_id, "gate-review", "r1", 5, 4), item(sup_id, "land-direct", "r2", 3, 2)],
      [item(sup_id, "hold-rework", "r3", 1, 2)],
      [
        item(sup_id, "gate-review", "r4", 2, 3),
        item(sup_id, "hold-rework", "r5", 7, 5),
        item(sup_id, "land-direct", "r6", 1, 3)
      ]
    ]

    store =
      Enum.reduce(Enum.with_index(batches, 2), store, fn {batch, seq}, st ->
        {:ok, st, _} = Store.accrue_evidence(st, %{}, sup_id, [["g/n", seq]], batch)
        st
      end)

    snapshots = Store.snapshots_for(store, sup_id)
    assert length(snapshots) == 4

    # Replay: snapshot 0 from the seeds, then each batch in order.
    {:ok, sup} = Store.fetch_superposition(store, sup_id)
    replayed0 = Kernel.normalise_seeds(sup["branches"])
    assert Kernel.weight_vector(replayed0) == hd(snapshots)["weights"]

    Enum.reduce(Enum.zip(tl(snapshots), batches), replayed0, fn {snap, batch}, weights ->
      replayed = Kernel.apply_batch(weights, batch)
      assert Kernel.weight_vector(replayed) == snap["weights"]
      assert Canonical.encode(Kernel.weight_vector(replayed)) == Canonical.encode(snap["weights"])
      replayed
    end)
  end

  test "C2: every snapshot sums to exactly SCALE and provenance is total" do
    {store, _sup, sup_id} = open("g/n", "g")

    {:ok, store, _} =
      Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [
        item(sup_id, "gate-review", "rx", 9, 2)
      ])

    for snap <- Store.snapshots_for(store, sup_id) do
      assert snap["weights"] |> Enum.map(& &1["weight"]) |> Enum.sum() == Kernel.scale()

      for ev <- snap["batch"] do
        assert is_map(ev["provenance"])
        assert ev["provenance"]["id"] != nil
      end

      branch_ids = Enum.map(snap["weights"], & &1["branch_id"])
      assert branch_ids == Enum.sort(branch_ids)
      assert length(branch_ids) == 3
    end
  end

  test "C2: an accrual naming an unresolvable provenance is refused" do
    {store, _sup, sup_id} = open("g/n", "g")
    view = %{resolves: fn id -> id != "ghost" end}
    bad = item(sup_id, "gate-review", "ghost", 2, 1)

    assert {:refusal, "unresolvable_provenance"} =
             Store.accrue_evidence(store, view, sup_id, [["g/n", 2]], [bad])

    # Nothing was written (I4: no weight change without its record).
    assert length(Store.snapshots_for(store, sup_id)) == 1
  end

  test "opening refusals: zero seed, duplicate branch, second open, landed node" do
    base = [
      %{"slug" => "a", "candidate_state" => "gated", "label" => "A", "seed_weight" => 1},
      %{"slug" => "b", "candidate_state" => "landed", "label" => "B", "seed_weight" => 1}
    ]

    zero = [
      %{"slug" => "a", "candidate_state" => "gated", "label" => "A", "seed_weight" => 0}
      | tl(base)
    ]

    assert {:refusal, "zero_seed_weight"} =
             Store.open_superposition(Store.new(), %{}, "x/n", "x", [["x/n", 1]], 1, zero)

    dup = [
      %{"slug" => "a", "candidate_state" => "gated", "label" => "A", "seed_weight" => 1},
      %{"slug" => "b", "candidate_state" => "gated", "label" => "A", "seed_weight" => 1}
    ]

    assert {:refusal, "duplicate_branch"} =
             Store.open_superposition(Store.new(), %{}, "x/n", "x", [["x/n", 1]], 1, dup)

    {:ok, store, _} =
      Store.open_superposition(Store.new(), %{}, "x/n", "x", [["x/n", 1]], 1, base)

    assert {:refusal, "superposition_already_open"} =
             Store.open_superposition(store, %{}, "x/n", "x", [["x/n", 1]], 1, base)

    landed_view = %{landed_nodes: MapSet.new(["x/n"])}

    assert {:refusal, "node_landed"} =
             Store.open_superposition(Store.new(), landed_view, "x/n", "x", [["x/n", 1]], 1, base)

    one = [%{"slug" => "a", "candidate_state" => "gated", "label" => "A", "seed_weight" => 1}]

    assert {:refusal, "branch_count"} =
             Store.open_superposition(Store.new(), %{}, "x/n", "x", [["x/n", 1]], 1, one)
  end

  test "same candidate state with distinct labels is a legal branch pair (§4.2)" do
    specs = [
      %{"slug" => "a", "candidate_state" => "gated", "label" => "A path", "seed_weight" => 1},
      %{"slug" => "b", "candidate_state" => "gated", "label" => "B path", "seed_weight" => 1}
    ]

    assert {:ok, _store, sup} =
             Store.open_superposition(Store.new(), %{}, "x/n", "x", [["x/n", 1]], 1, specs)

    assert length(sup["branches"]) == 2
  end

  test "accrual refusals: empty batch, unknown branch, degenerate factor" do
    {store, _sup, sup_id} = open("g/n", "g")
    assert {:refusal, "empty_batch"} = Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [])

    assert {:refusal, "unknown_branch"} =
             Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [
               item(sup_id, "nope", "r", 2, 1)
             ])

    assert {:refusal, "degenerate_factor"} =
             Store.accrue_evidence(store, %{}, sup_id, [["g/n", 2]], [
               item(sup_id, "gate-review", "r", 1, 1)
             ])

    assert {:refusal, "superposition_not_found"} =
             Store.accrue_evidence(store, %{}, "g/n#s9", [["g/n", 2]], [
               item(sup_id, "gate-review", "r", 2, 1)
             ])
  end

  test "a branch driven to weight 0 remains a branch (§3.2, M5)" do
    {store, _sup, sup_id} = open("g/n", "g")
    # Oppose hold-rework overwhelmingly, repeatedly.
    store =
      Enum.reduce(2..8, store, fn seq, st ->
        {:ok, st, _} =
          Store.accrue_evidence(st, %{}, sup_id, [["g/n", seq]], [
            item(sup_id, "hold-rework", "opp#{seq}", 1, 1_000_000)
          ])

        st
      end)

    weights = Store.current_weights(store, sup_id)
    assert length(weights) == 3
    assert weights |> Enum.map(&elem(&1, 1)) |> Enum.sum() == Kernel.scale()
  end
end
