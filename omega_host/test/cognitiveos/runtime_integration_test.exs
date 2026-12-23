defmodule OmegaHost.Cognitiveos.RuntimeIntegrationTest do
  @moduledoc """
  W5 end-to-end proof: a real phase node is driven through the
  host's actual phase machine (`OmegaHost.Continuum.Machine`,
  running in its real `OmegaHost.Continuum.Node` process) by a
  driver wrapper (`OmegaHost.Cognitiveos.Runtime`) whose plane legs
  are injected — the estate test env disables the ledger and flow
  (config/test.exs), so the injected driver mirrors
  `Driver.transition/2`'s discipline (LAND evidence precheck →
  node process → seq from history length) over an in-memory receipt
  set standing in for the ledger's receipt leg. The machine, the
  node process, the Runtime wrapper and the W4 CognitiveOS store /
  kernel / tables shapes are all the real code; only the Databend /
  JetStream legs are the injected seam, exactly as the twins'
  suites treat the plane. No live-plane proof is claimed here.
  """
  use ExUnit.Case, async: false

  alias OmegaHost.Cognitiveos.{Canonical, Runtime, Store}
  alias OmegaHost.Continuum.{Machine, Node}

  @graph "w5e2e"

  # ------------------------------------------------------------------
  # Injected plane: an Agent holding the receipt ids the "ledger"
  # resolves, plus a driver that follows Driver's discipline over it.

  defp start_plane do
    {:ok, plane} = Agent.start_link(fn -> MapSet.new() end)
    plane
  end

  defp injected_driver(plane) do
    fn node_id, event ->
      if event["type"] == "LAND" and
           not ledger_resolves?(plane, event["evidenceRef"]) do
        {:refused, "evidence ref does not resolve"}
      else
        {:ok, _pid} = Node.ensure_node(node_id)

        case Node.send_event(node_id, event) do
          {:ok, record} ->
            seq = node_id |> Node.machine() |> Machine.history() |> length()
            {:ok, record, seq}

          {:refused, state} ->
            {:refused, "machine refused #{event["type"]} in state #{state}"}
        end
      end
    end
  end

  defp ledger_resolves?(plane, "ledger://receipts/" <> id),
    do: Agent.get(plane, &MapSet.member?(&1, id))

  defp ledger_resolves?(_plane, _other), do: false

  # A receipt recorded for the phase's work: seeded into the runtime
  # record (provenance leg) and into the injected ledger (the leg
  # the driver's LAND guard resolves against).
  defp seed_receipt(rt, plane, receipt_id) do
    {:ok, rt} = Runtime.record_receipt(rt, receipt_id, "w5.work", "recorded", "w5 e2e")
    Agent.update(plane, &MapSet.put(&1, receipt_id))
    rt
  end

  defp item(sup_id, slug, num, den, receipt_id) do
    %{
      "evidence_id" => "ev/" <> receipt_id,
      "target_branch_id" => sup_id <> "/" <> slug,
      "factor" => %{"num" => num, "den" => den},
      "provenance" => %{
        "hash" => Canonical.hash_raw(receipt_id),
        "id" => receipt_id,
        "kind" => "receipt"
      },
      "kind" => "receipt",
      "note" => nil
    }
  end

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

  defp weights_of(rt, sup_id) do
    rt |> Runtime.store() |> Store.latest_snapshot(sup_id) |> Map.get("weights")
  end

  defp weight_map(rt, sup_id) do
    Map.new(weights_of(rt, sup_id), fn %{"branch_id" => id, "weight" => w} -> {id, w} end)
  end

  test "the seam ships behind the host config flag, default off" do
    assert Runtime.enabled?() == false
  end

  test "full lifecycle: propose → activate → open → accrue → gate → approve → accrue → land (frozen)" do
    plane = start_plane()
    node = "#{@graph}/phase-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))

    # propose → activate: the node starts proposed; ACTIVATE drives
    # the real machine in its real process. No superposition yet.
    assert Node.ensure_node(node) |> elem(0) == :ok
    assert Machine.state(Node.machine(node)) == "proposed"
    {:ok, rt, activated} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    assert activated["to"] == "active"
    assert activated["seq"] == 1
    assert activated["emergence"] == nil

    # open: generation 1, seeds normalised 5/3/2 → 500M/300M/200M.
    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs())
    sup_id = sup["superposition_id"]
    assert sup_id == node <> "#s1"

    assert weight_map(rt, sup_id) == %{
             (sup_id <> "/gate-review") => 500_000_000,
             (sup_id <> "/hold-rework") => 300_000_000,
             (sup_id <> "/land-direct") => 200_000_000
           }

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["status"] == "open"
    assert readout["measurements"]["concentration"] == 500_000_000
    assert readout["band"] == "gamma"
    assert readout["level"] == "gamma"

    # evidence accrual: a recorded work receipt boosts gate-review
    # ×3 — weights move exactly per §4.1 (750M / 150M / 100M).
    rt = seed_receipt(rt, plane, "w5-work-1")

    {:ok, rt, snapshot} =
      Runtime.accrue(rt, node, [item(sup_id, "gate-review", 3, 1, "w5-work-1")])

    assert snapshot["snapshot_seq"] == 1
    assert weight_map(rt, sup_id)[sup_id <> "/gate-review"] == 750_000_000
    assert weight_map(rt, sup_id)[sup_id <> "/hold-rework"] == 150_000_000
    assert weight_map(rt, sup_id)[sup_id <> "/land-direct"] == 100_000_000

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["measurements"]["concentration"] == 750_000_000
    assert readout["band"] == "delta"
    assert readout["level"] == "delta"

    # provenance is total: an item citing no recorded receipt is refused.
    assert {:refusal, "unresolvable_provenance", rt} =
             Runtime.accrue(rt, node, [item(sup_id, "gate-review", 2, 1, "no-such-receipt")])

    # gate: the kernel transition is driven (seq 2), then the gate
    # emergence is recorded against it — argmax is gate-review.
    {:ok, rt, gated} =
      Runtime.transition(rt, node, %{"type" => "GATE", "question" => "Proceed to land?"})

    assert gated["to"] == "gated"
    assert gated["seq"] == 2
    emergence = gated["emergence"]
    assert emergence["kind"] == "gate"
    assert emergence["emergence_id"] == node <> "@2:emerge:gate"
    assert emergence["transition_seq"] == 2
    assert emergence["emerged_branch_id"] == sup_id <> "/gate-review"
    assert emergence["emerged_state"] == "gated"
    assert emergence["question"] == "Proceed to land?"
    assert emergence["evidence_ref"] == nil
    assert emergence["tables_row"]["kind"] == "gate"
    assert emergence["tables_row"]["emergence_id"] == emergence["emergence_id"]
    assert Store.status(Runtime.store(rt), sup) == "gate_emerged"
    assert Machine.state(Node.machine(node)) == "gated"

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["status"] == "gate_emerged"
    assert [%{"kind" => "gate", "transition_seq" => 2}] = readout["emergences"]

    # approve: re-evaluation only — currency attached, weights untouched.
    {:ok, rt, approved} = Runtime.transition(rt, node, %{"type" => "GATE_APPROVE"})
    assert approved["to"] == "active"
    assert approved["currency"]["current"] == true
    assert approved["emergence"] == nil
    assert weight_map(rt, sup_id)[sup_id <> "/gate-review"] == 750_000_000

    # second accrual: land-direct ×20 — 258620690 / 51724138 / 689655172.
    rt = seed_receipt(rt, plane, "w5-work-2")
    {:ok, rt, _} = Runtime.accrue(rt, node, [item(sup_id, "land-direct", 20, 1, "w5-work-2")])

    assert weight_map(rt, sup_id) == %{
             (sup_id <> "/gate-review") => 258_620_690,
             (sup_id <> "/hold-rework") => 51_724_138,
             (sup_id <> "/land-direct") => 689_655_172
           }

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["measurements"]["concentration"] == 689_655_172
    assert readout["band"] == "gamma"
    assert readout["level"] == "gamma"

    # land: the LAND evidence receipt is recorded, the kernel LAND
    # is driven (seq 4), and the land emergence freezes the
    # superposition — argmax land-direct, current + settled.
    rt = seed_receipt(rt, plane, "w5-land-evidence")
    land_ref = "ledger://receipts/w5-land-evidence"

    {:ok, rt, landed} =
      Runtime.transition(rt, node, %{"type" => "LAND", "evidenceRef" => land_ref})

    assert landed["to"] == "landed"
    assert landed["seq"] == 4
    emergence = landed["emergence"]
    assert emergence["kind"] == "land"
    assert emergence["emergence_id"] == node <> "@4:emerge:land"
    assert emergence["emerged_branch_id"] == sup_id <> "/land-direct"
    assert emergence["emerged_state"] == "landed"
    assert emergence["evidence_ref"] == land_ref
    assert emergence["tables_row"]["kind"] == "land"
    assert emergence["tables_row"]["evidence_ref"] == land_ref
    assert length(emergence["decision_trace"]) == 3
    assert Store.status(Runtime.store(rt), sup) == "land_emerged"
    assert Machine.state(Node.machine(node)) == "landed"

    # frozen: the readout still derives from the record, the status
    # is land_emerged, and no further accrual can move the weights.
    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["status"] == "land_emerged"
    assert readout["level"] == "gamma"
    assert readout["measurements"]["concentration"] == 689_655_172
    assert Enum.map(readout["emergences"], & &1["kind"]) == ["gate", "land"]

    assert {:refusal, "no_open_superposition", rt} =
             Runtime.accrue(rt, node, [item(sup_id, "land-direct", 2, 1, "w5-work-1")])

    assert {:refusal, "superposition_closed"} =
             Store.accrue_evidence(
               Runtime.store(rt),
               %{resolves: fn _ -> true end, landed_nodes: MapSet.new(), current: true, settled: true},
               sup_id,
               [[node, 4]],
               [
               item(sup_id, "land-direct", 2, 1, "w5-work-1")
             ])

    # the machine itself is terminal: a second LAND is refused.
    assert {:refused, _why, _rt} =
             Runtime.transition(rt, node, %{"type" => "LAND", "evidenceRef" => land_ref})
  end

  test "LAND is refused before driving when recorded evidence is still unaccrued (stale)" do
    plane = start_plane()
    node = "#{@graph}/stale-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))

    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs())
    sup_id = sup["superposition_id"]

    # An evidence item is recorded against the node but not accrued:
    # the superposition is not current, so the §5.3 precheck refuses
    # the LAND drive itself — the machine never moves.
    rt = seed_receipt(rt, plane, "w5-pending-1")
    pending_item = item(sup_id, "land-direct", 10, 1, "w5-pending-1")
    rt = Runtime.note_evidence(rt, node, pending_item)
    assert Runtime.currency(rt, node)["current"] == false

    rt = seed_receipt(rt, plane, "w5-land-evidence-stale")

    assert {:refused, "stale_superposition", rt} =
             Runtime.transition(rt, node, %{
               "type" => "LAND",
               "evidenceRef" => "ledger://receipts/w5-land-evidence-stale"
             })

    assert Machine.state(Node.machine(node)) == "active"
    assert length(Machine.history(Node.machine(node))) == 1
    assert Store.emergences(Runtime.store(rt)) == []

    # Accrue the pending item (weights: land-direct ×10 over
    # 500/300/200 → argmax land-direct), then the same LAND lands
    # and emerges.
    {:ok, rt, _} = Runtime.accrue(rt, node, [pending_item])
    assert Runtime.currency(rt, node)["current"] == true

    {:ok, rt, landed} =
      Runtime.transition(rt, node, %{
        "type" => "LAND",
        "evidenceRef" => "ledger://receipts/w5-land-evidence-stale"
      })

    assert landed["emergence"]["kind"] == "land"
    assert landed["emergence"]["emerged_branch_id"] == sup_id <> "/land-direct"
    assert Store.status(Runtime.store(rt), sup) == "land_emerged"
  end

  test "REPROPOSE re-superposes: next generation restores the gate-emergence weights exactly" do
    plane = start_plane()
    node = "#{@graph}/repropose-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))

    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs())
    sup_id = sup["superposition_id"]

    rt = seed_receipt(rt, plane, "w5-repropose-work")

    {:ok, rt, _} =
      Runtime.accrue(rt, node, [item(sup_id, "gate-review", 3, 1, "w5-repropose-work")])

    {:ok, rt, gated} = Runtime.transition(rt, node, %{"type" => "GATE", "question" => "Ship it?"})
    gate_weights = gated["emergence"]["weights_at_emergence"]

    {:ok, rt, rejected} =
      Runtime.transition(rt, node, %{"type" => "GATE_REJECT", "reason" => "not yet"})

    assert rejected["to"] == "held"
    assert rejected["currency"]["current"] == true

    {:ok, rt, reproposed} = Runtime.transition(rt, node, %{"type" => "REPROPOSE"})
    assert reproposed["to"] == "proposed"
    new_sup = reproposed["resuperposed"]
    assert new_sup["generation"] == 2
    assert new_sup["supersedes"] == sup_id
    assert new_sup["superposition_id"] == node <> "#s2"
    # Snapshot 0 of generation 2 is exactly the gate-emergence vector.
    assert weights_of(rt, new_sup["superposition_id"]) == gate_weights
    assert Store.status(Runtime.store(rt), sup) == "resuperposed"
    assert Store.status(Runtime.store(rt), new_sup) == "open"

    # The new generation is live: the node re-activates and accrues.
    # Its branches are the prior generation's, carried by reference
    # (§5.4) — branch ids still name generation 1, exactly as recorded.
    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    rt = seed_receipt(rt, plane, "w5-repropose-work-2")

    {:ok, rt, snapshot} =
      Runtime.accrue(rt, node, [item(sup_id, "land-direct", 4, 1, "w5-repropose-work-2")])

    assert snapshot["superposition_id"] == new_sup["superposition_id"]

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["generation"] == 2
    assert readout["superposition_id"] == new_sup["superposition_id"]
  end

  test "readout window: sustained multiplicity over 5 snapshots / 3+ transitions reads delta; graph + JSON shapes" do
    plane = start_plane()
    node = "#{@graph}/window-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))

    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})

    equal_specs = [
      %{
        "slug" => "gate-review",
        "candidate_state" => "gated",
        "label" => "Gate review path",
        "seed_weight" => 1
      },
      %{
        "slug" => "hold-rework",
        "candidate_state" => "held",
        "label" => "Hold for rework",
        "seed_weight" => 1
      },
      %{
        "slug" => "land-direct",
        "candidate_state" => "landed",
        "label" => "Direct landing path",
        "seed_weight" => 1
      }
    ]

    {:ok, rt, sup} = Runtime.open_phase(rt, node, equal_specs)
    sup_id = sup["superposition_id"]

    # Four mild accruals at successive cuts: 5 snapshots spanning 5
    # distinct transition seqs, every snapshot genuinely multi-branch
    # (Neff_micro ≥ 2_000_000 throughout) — sustainment of multiplicity.
    slugs = ["gate-review", "hold-rework", "land-direct", "gate-review"]

    rt =
      Enum.reduce(Enum.with_index(slugs, 2), rt, fn {slug, seq}, rt ->
        receipt = "w5-window-#{seq}"
        rt = seed_receipt(rt, plane, receipt)

        {:ok, rt, _} =
          Runtime.accrue(rt, node, [item(sup_id, slug, 11, 10, receipt)], cut: [[node, seq]])

        rt
      end)

    {:ok, readout} = Runtime.readout(rt, node)
    assert readout["window"]["snapshot_count"] == 5
    assert readout["window"]["distinct_transition_seqs"] >= 3
    assert readout["window"]["sustain_mult"] == true
    assert readout["window"]["sustain_conv"] == false
    assert readout["level"] == "delta"
    assert length(readout["snapshots"]) == 5
    assert Enum.all?(readout["snapshots"], &(&1["neff_micro"] >= 2_000_000))

    graph = Runtime.graph_readout(rt, @graph)
    assert Enum.any?(graph["nodes"], &(&1["node_id"] == node and &1["level"] == "delta"))

    {:ok, json} = Runtime.readout_json(rt, node)
    assert json =~ "\"level\":\"delta\""
    assert json =~ "\"sustain_mult\":true"
  end

  test "F23-F25: live LAND persist failure is retryable and lands on retry" do
    plane = start_plane()
    node = "#{@graph}/landretry-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))
    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs())
    sup_id = sup["superposition_id"]
    rt = seed_receipt(rt, plane, "w5-land-retry-work")
    {:ok, rt, _} = Runtime.accrue(rt, node, [item(sup_id, "land-direct", 20, 1, "w5-land-retry-work")])
    rt = seed_receipt(rt, plane, "w5-land-retry-evidence")
    live_rt = %{rt | live: true}
    assert {:error, _reason, rt2} = Runtime.transition(live_rt, node, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/w5-land-retry-evidence"})
    assert Store.emergences(Runtime.store(rt2)) == []
    assert Store.status(Runtime.store(rt2), sup) == "open"
    seq = Runtime.seq_of(rt2, node)
    assert {:ok, rt3, result} = Runtime.retry_emergence(%{rt2 | live: false}, node, seq)
    assert result["emergence"]["kind"] == "land"
    assert Store.status(Runtime.store(rt3), sup) == "land_emerged"
  end

  test "F24-F25: live REPROPOSE persist failure returns pre-resuperpose runtime and is retryable" do
    plane = start_plane()
    node = "#{@graph}/reproposeretry-#{System.unique_integer([:positive])}"
    rt = Runtime.new(driver: injected_driver(plane))
    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "ACTIVATE"})
    {:ok, rt, sup} = Runtime.open_phase(rt, node, specs())
    sup_id = sup["superposition_id"]
    rt = seed_receipt(rt, plane, "w5-repropose-retry-work")
    {:ok, rt, _} = Runtime.accrue(rt, node, [item(sup_id, "gate-review", 3, 1, "w5-repropose-retry-work")])
    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "GATE", "question" => "Ship?"})
    {:ok, rt, _} = Runtime.transition(rt, node, %{"type" => "GATE_REJECT", "reason" => "not yet"})
    assert {:error, _reason, rt2} = Runtime.transition(%{rt | live: true}, node, %{"type" => "REPROPOSE"})
    assert Enum.map(Store.superpositions(Runtime.store(rt2)), & &1["generation"]) == [1]
    assert Store.status(Runtime.store(rt2), sup) == "gate_emerged"
    seq = Runtime.seq_of(rt2, node)
    assert {:ok, rt3, result} = Runtime.retry_resuperpose(%{rt2 | live: false}, node, seq)
    assert result["resuperposed"]["generation"] == 2
    assert Store.status(Runtime.store(rt3), sup) == "resuperposed"
    _ = sup_id
  end
end
