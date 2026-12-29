defmodule CosmoHost.Cognitiveos.SpecGapsRuntimeTest do
  @moduledoc """
  Runtime rows of the CognitiveOS SPEC 1.0.0 gap map (G12, G21, G22,
  G28, G43): a real phase node in the real machine, the plane legs
  left out (the test env disables the ledger).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Cognitiveos
  alias CosmoHost.Cognitiveos.{Canonical, Kernel, Runtime, Store}
  alias CosmoHost.Continuum.{Machine, Node}

  defp driver do
    fn node_id, event ->
      {:ok, _pid} = Node.ensure_node(node_id)

      case Node.send_event(node_id, event) do
        {:ok, record} ->
          {:ok, record, node_id |> Node.machine() |> Machine.history() |> length()}

        {:refused, state} ->
          {:refused, "machine refused #{event["type"]} in state #{state}"}
      end
    end
  end

  defp drive(rt, node, event, opts \\ []) do
    {:ok, rt, result} = Runtime.transition(rt, node, event, opts)
    {rt, result}
  end

  # An active node with an open three-branch superposition.
  defp open_node(rt) do
    node = "gaps/phase-#{System.unique_integer([:positive])}"
    {rt, _} = drive(rt, node, %{"type" => "ACTIVATE"})

    specs =
      for {slug, state, seed} <- [
            {"gate-review", "gated", 5},
            {"hold-rework", "held", 3},
            {"land-direct", "landed", 2}
          ] do
        %{"slug" => slug, "candidate_state" => state, "label" => slug, "seed_weight" => seed}
      end

    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs)
    {rt, node, sup["superposition_id"]}
  end

  defp receipt(rt, id) do
    {:ok, rt} = Runtime.record_receipt(rt, id, "gaps.work", "recorded")
    rt
  end

  defp item(sup_id, slug, factor, receipt_id, kind \\ "receipt") do
    %{
      "evidence_id" => "ev/" <> receipt_id,
      "target_branch_id" => sup_id <> "/" <> slug,
      "factor" => %{"num" => factor, "den" => 1},
      "provenance" => %{
        "hash" => Canonical.hash_raw(receipt_id),
        "id" => receipt_id,
        "kind" => "receipt"
      },
      "kind" => kind,
      "note" => nil
    }
  end

  defp snapshots(rt, sup_id), do: rt |> Runtime.store() |> Store.snapshots_for(sup_id)

  defp applied(weights, batch) do
    weights
    |> Kernel.weights_from_vector()
    |> Kernel.apply_batch(batch)
    |> Kernel.weight_vector()
  end

  defp repropose(rt, node, opts \\ []) do
    {rt, _} = drive(rt, node, %{"type" => "HOLD", "reason" => "rework"})
    drive(rt, node, %{"type" => "REPROPOSE"}, opts)
  end

  defp land(rt, node, sup_id) do
    Runtime.transition(
      rt,
      node,
      %{"type" => "LAND", "evidenceRef" => "ledger://receipts/gaps-land"},
      designated: sup_id <> "/land-direct"
    )
  end

  describe "REPROPOSE applies pending evidence (G22)" do
    test "pending items are accrued on the new generation at the REPROPOSE cut" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      rt = receipt(rt, "gaps-pending")
      pending = item(sup_id, "land-direct", 4, "gaps-pending")
      rt = Runtime.note_evidence(rt, node, pending)

      {rt, result} = repropose(rt, node)

      assert result["pending_refusal"] == nil
      [restored, accrued] = snapshots(rt, result["resuperposed"]["superposition_id"])
      assert accrued["weights"] == applied(restored["weights"], [pending])
      assert accrued["cut"] == [[node, result["seq"]]]
      assert Runtime.currency(rt, node)["current"]
    end

    test "an item both passed in :extra_batches and pending is applied once" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      rt = receipt(rt, "gaps-twice")
      pending = item(sup_id, "land-direct", 4, "gaps-twice")
      rt = Runtime.note_evidence(rt, node, pending)

      {rt, result} = repropose(rt, node, extra_batches: [{[[node, 1]], [pending]}])

      [restored, accrued] = snapshots(rt, result["resuperposed"]["superposition_id"])
      assert accrued["weights"] == applied(restored["weights"], [pending])
      assert Runtime.pending_evidence(rt, node) == []
    end

    test "a refused pending batch keeps the new generation and stays pending" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      pending = item(sup_id, "land-direct", 4, "gaps-unrecorded")
      rt = Runtime.note_evidence(rt, node, pending)

      {rt, result} = repropose(rt, node)

      assert result["pending_refusal"] == "unresolvable_provenance"
      assert result["resuperposed"]["generation"] == 2
      assert [_restored] = snapshots(rt, result["resuperposed"]["superposition_id"])
      assert Runtime.pending_evidence(rt, node) == [pending]
    end
  end

  describe "defer_evidence/4 (G12)" do
    test "a deferred coupling item unblocks LAND without moving weights" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      rt = receipt(rt, "gaps-coupled")

      rt =
        Runtime.note_evidence(
          rt,
          node,
          item(sup_id, "gate-review", 9, "gaps-coupled", "coupling")
        )

      before = snapshots(rt, sup_id)
      assert {:refused, "stale_superposition", rt} = land(rt, node, sup_id)

      assert {:ok, rt} = Runtime.defer_evidence(rt, node, "ev/gaps-coupled", "out of scope")

      assert [
               %{
                 "report_kind" => "deferred_evidence",
                 "snapshot_seq" => 0,
                 "report" => %{"evidence_id" => "ev/gaps-coupled", "reason" => "out of scope"}
               }
             ] = Store.reports(Runtime.store(rt))

      assert {:ok, rt, landed} = land(rt, node, sup_id)
      assert landed["emergence"]["kind"] == "land"
      assert snapshots(rt, sup_id) == before
    end

    test "a receipt item cannot be deferred and LAND stays stale" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      rt = Runtime.note_evidence(rt, node, item(sup_id, "gate-review", 2, "gaps-receipt"))

      assert {:refusal, "not_deferrable", rt} =
               Runtime.defer_evidence(rt, node, "ev/gaps-receipt", "no")

      assert {:refusal, "no_pending_evidence", rt} =
               Runtime.defer_evidence(rt, node, "ev/other", "no")

      assert {:refused, "stale_superposition", _rt} = land(rt, node, sup_id)
    end

    test "deferring a coupling item keeps the receipt item that shares its id" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      due = item(sup_id, "gate-review", 2, "gaps-shared")
      coupled = item(sup_id, "hold-rework", 9, "gaps-shared", "coupling")
      rt = rt |> Runtime.note_evidence(node, due) |> Runtime.note_evidence(node, coupled)

      assert {:ok, rt} = Runtime.defer_evidence(rt, node, "ev/gaps-shared", "out of scope")
      assert Runtime.pending_evidence(rt, node) == [due]
      assert {:refused, "stale_superposition", _rt} = land(rt, node, sup_id)
    end

    test "accruing one item keeps the same id pending on another branch" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      rt = receipt(rt, "gaps-split")
      one = item(sup_id, "gate-review", 2, "gaps-split")
      other = item(sup_id, "hold-rework", 3, "gaps-split")
      rt = rt |> Runtime.note_evidence(node, one) |> Runtime.note_evidence(node, other)

      assert {:ok, rt, _snapshot} = Runtime.accrue(rt, node, [one])
      assert Runtime.pending_evidence(rt, node) == [other]
    end

    test "nothing is deferred without an open superposition or after LAND" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))

      assert {:refusal, "no_open_superposition", rt} =
               Runtime.defer_evidence(rt, "gaps/never-opened", "ev/x", "no")

      {:ok, rt, _} = land(rt, node, sup_id)
      rt = Runtime.note_evidence(rt, node, item(sup_id, "gate-review", 2, "late", "coupling"))

      assert {:refusal, "node_landed", rt} = Runtime.defer_evidence(rt, node, "ev/late", "no")
      assert Store.reports(Runtime.store(rt)) == []
    end

    test "a failed live insert leaves the item pending" do
      {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
      pending = item(sup_id, "gate-review", 2, "gaps-live", "emergence")
      rt = Runtime.note_evidence(%{rt | live: true}, node, pending)

      assert {:error, :ledger_disabled, rt} =
               Runtime.defer_evidence(rt, node, "ev/gaps-live", "later")

      assert Runtime.pending_evidence(rt, node) == [pending]
    end
  end

  @tag :tmp_dir
  test "a recorded emergence is refused before anything is written (G31)", %{tmp_dir: tmp} do
    test = self()

    CosmoHost.TestDatabend.start!(tmp, fn sql ->
      send(test, {:sql, sql})

      if sql =~ "SELECT emergence_id", do: [["recorded"]], else: []
    end)

    {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))
    view = %{transitions: %{{node, 4} => %{"event" => "GATE", "question" => "Q?"}}}

    assert {:error, "duplicate_emergence", _store} =
             Cognitiveos.emerge_at_gate_live(Runtime.store(rt), view, sup_id, %{"seq" => 4})

    assert {:messages, messages} = Process.info(self(), :messages)
    statements = for {:sql, sql} <- messages, do: sql
    assert Enum.any?(statements, &(&1 =~ "SELECT emergence_id"))
    refute Enum.any?(statements, &(&1 =~ ~r/^(REPLACE|INSERT)/))
  end

  test "the readout cites the constants of its rule (G28)" do
    {rt, node, _sup_id} = open_node(Runtime.new(driver: driver()))

    {:ok, json} = Runtime.readout_json(rt, node)

    assert Jason.decode!(json)["constants"] == Kernel.readout_constants()
  end

  test "a refused Spacetime collapse writes no emergence at GATE or LAND (G43)" do
    rt = Runtime.new(driver: driver(), spacetime: fn _, _, _ -> nil end)
    {rt, node, sup_id} = open_node(rt)

    {rt, gated} = drive(rt, node, %{"type" => "GATE", "question" => "Ship?"})
    assert gated["to"] == "gated"
    assert gated["emergence"] == nil
    assert gated["emergence_refusal"] == "spacetime_collapse_refused"

    {rt, _} = drive(rt, node, %{"type" => "GATE_APPROVE"})
    {:ok, rt, landed} = land(rt, node, sup_id)
    assert landed["to"] == "landed"
    assert landed["emergence"] == nil
    assert landed["emergence_refusal"] == "spacetime_collapse_refused"

    store = Runtime.store(rt)
    assert Store.emergences(store) == []
    refute Enum.any?(Map.values(store.receipts), &(&1["tool"] == "cognitiveos.emergence"))

    # An explicit citation on the same runtime still emerges.
    {rt, other, _} = open_node(rt)
    citation = %{"collapse_id" => "c-1", "assembly_id" => "a-1"}

    {_rt, cited} =
      drive(rt, other, %{"type" => "GATE", "question" => "Ship?"}, spacetime: citation)

    assert cited["emergence"]["spacetime_collapse_id"] == "c-1"
    assert cited["emergence"]["spacetime_assembly_id"] == "a-1"
  end

  test "REPROPOSE restores the latest snapshot, not the gate-emergence vector (G21)" do
    {rt, node, sup_id} = open_node(Runtime.new(driver: driver()))

    {rt, gated} = drive(rt, node, %{"type" => "GATE", "question" => "Ship?"})
    {rt, _} = drive(rt, node, %{"type" => "GATE_APPROVE"})
    rt = receipt(rt, "gaps-after-gate")
    boost = item(sup_id, "land-direct", 20, "gaps-after-gate")
    {:ok, rt, accrued} = Runtime.accrue(rt, node, [boost])

    {rt, result} = repropose(rt, node)

    [restored] = snapshots(rt, result["resuperposed"]["superposition_id"])
    assert restored["weights"] == accrued["weights"]
    refute restored["weights"] == gated["emergence"]["weights_at_emergence"]
  end
end
