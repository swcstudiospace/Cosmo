defmodule OmegaHost.Spacetime.ConformanceTest do
  @moduledoc """
  The S-series [PROPOSED] conformance checks (SPEC §14) as executable
  tests over recorded artefacts, plus the lifecycle composition with
  the existing phase machine: a node assembled → gated →
  gate-collapse → landed with land-collapse.

  S1 assembly determinism · S2 provenance completeness · S3 collapse
  recorded for LAND (and GATE) · S4 coupling propagation · S5
  settled requires reconciled prefix · S6 decay and re-assembly ·
  S7 landed field frozen · S8 continuum-agnostic application
  (data-mesh + event-currents scoped S1–S3).
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Continuum.Machine
  alias OmegaHost.Spacetime
  alias OmegaHost.Spacetime.{Canonical, Coupling, Kernel, Store}

  # ------------------------------------------------------------------
  # Fixture builders

  defp ref(kind, id), do: %{"kind" => kind, "id" => id, "hash" => Canonical.hash_raw(id)}

  defp cand(id, kind, key, r, opts \\ []) do
    %{
      "component_id" => id,
      "kind" => kind,
      "key" => key,
      "value_ref" => r,
      "provenance" => r,
      "source_seq" => Keyword.get(opts, :source_seq, 0),
      "token_estimate" => Keyword.get(opts, :estimate, 10),
      "mandatory" => Keyword.get(opts, :mandatory, false),
      "provenance_resolves" => true,
      "superseded_at_cut" => false
    }
  end

  defp params do
    %{
      "assembly_version" => "1.0.0",
      "component_priorities" => %{
        "constraint" => 60,
        "evidence" => 40,
        "flow" => 30,
        "ledger" => 50,
        "skill" => 20
      },
      "token_budget" => 4096
    }
  end

  defp base_candidates(node, seq, extra \\ []) do
    history = ref("ledger_row", "continuum_transitions/#{node}@#{seq}")

    [
      cand("ledger/#{node}/history", "ledger", node, history,
        mandatory: true,
        source_seq: seq
      ),
      cand("constraint/task", "constraint", "task", ref("artefact", "task:#{node}"),
        mandatory: true
      )
    ] ++ extra
  end

  defp view(candidates, seq, reconciliation \\ "reconciled") do
    %{
      "candidates" => candidates,
      "reconciliation" => reconciliation,
      "reconciliation_detail" =>
        if(reconciliation == "reconciled",
          do: %{"history" => seq, "ledger" => seq, "flow" => seq}
        )
    }
  end

  defp assemble!(node, cut, v) do
    {:ok, field} = Kernel.assemble(node, cut, params(), v)
    field
  end

  defp counts(node, seq),
    do: %{node => %{"history" => seq, "ledger" => seq, "flow" => seq}}

  defp current_view(field, seqs, overrides \\ %{}) do
    components =
      Map.new(field["components"], fn comp ->
        {comp["component_id"],
         Map.merge(%{"resolves" => true, "superseded" => false, "current_hash" => nil},
           overrides[comp["component_id"]] || %{})}
      end)

    %{
      "seqs" => seqs,
      "components" => components,
      "mandatory_ids" =>
        Enum.filter(field["components"], fn comp ->
          comp["component_id"] in ["ledger/#{field["node_id"]}/history", "constraint/task"]
        end)
        |> Enum.map(& &1["component_id"]),
      "reconciliation" => field["reconciliation"]
    }
  end

  defp drive(machine, event) do
    {:ok, machine, _record} = Machine.send(machine, event)
    machine
  end

  # A full lifecycle on the real phase machine, with spacetime
  # collapses keyed to the driven transitions. Returns the artefacts.
  defp lifecycle(node \\ "g/n") do
    machine = Machine.new(node, "node", "test")
    machine = drive(machine, %{"type" => "ACTIVATE", "at" => "t1"})
    machine = drive(machine, %{"type" => "GATE", "question" => "Ship it?", "at" => "t2"})

    gate_field = assemble!(node, [[node, 2]], view(base_candidates(node, 2), 2))
    store = Store.new()
    {:inserted, store} = Store.record_assembly(store, gate_field)

    {:ok, store, gate_collapse} =
      Store.collapse_at_gate(store, gate_field, %{"seq" => 2, "question" => "Ship it?"}, "rcpt-gate-1")

    machine = drive(machine, %{"type" => "GATE_APPROVE", "at" => "t3"})

    store = Store.seed_receipt(store, "rcpt-land-1", "test.land", "pass", "evidence")
    machine = drive(machine, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/rcpt-land-1", "at" => "t4"})
    assert Machine.state(machine) == "landed"

    # §6.4(2): the collapsed field's cut includes the LAND transition
    # itself as the node's final seq, current and settled at that cut.
    land_field = assemble!(node, [[node, 4]], view(base_candidates(node, 4), 4))
    {:inserted, store} = Store.record_assembly(store, land_field)

    {:ok, store, land_collapse} =
      Store.collapse_at_land(
        store,
        land_field,
        %{"seq" => 4, "evidence_ref" => "ledger://receipts/rcpt-land-1"},
        current_view(land_field, %{node => 4}),
        counts(node, 4),
        "rcpt-collapse-land-1"
      )

    %{
      machine: machine,
      store: store,
      gate_field: gate_field,
      land_field: land_field,
      gate_collapse: gate_collapse,
      land_collapse: land_collapse
    }
  end

  # ------------------------------------------------------------------
  # S1 — Assembly determinism [PROPOSED]

  test "S1: a recorded assembly re-assembles byte-identically (and the §4.2 vector is its minimal case)" do
    %{store: store, land_field: field} = lifecycle()
    {:ok, recorded} = Store.fetch_assembly(store, field["assembly_id"])

    {:ok, rerun} =
      Kernel.assemble(field["node_id"], field["cut"], params(), view(base_candidates("g/n", 4), 4))

    assert Kernel.canonical_field(rerun) == Kernel.canonical_field(recorded)
    assert rerun["assembly_id"] == recorded["assembly_id"]
  end

  # ------------------------------------------------------------------
  # S2 — Provenance completeness [PROPOSED]

  test "S2: every recorded field's components carry exactly one resolving provenance; mandatory present" do
    %{store: store} = lifecycle()

    for field <- Store.assemblies(store) do
      assert field["components"] != []

      for comp <- field["components"] do
        assert is_map(comp["provenance"])
        assert comp["provenance"]["kind"] in ["receipt", "ledger_row", "flow_event", "artefact"]
        assert String.starts_with?(comp["provenance"]["hash"], "sha256:")
      end

      ids = Enum.map(field["components"], & &1["component_id"])
      assert "ledger/#{field["node_id"]}/history" in ids
      assert "constraint/task" in ids
    end
  end

  # ------------------------------------------------------------------
  # S3 — Collapse recorded for LAND [PROPOSED] (+ lifecycle)

  test "S3: land collapse keyed to the LAND seq, evidence verbatim, receipt resolves; gate collapse likewise" do
    %{store: store, machine: machine, land_collapse: land, gate_collapse: gate} = lifecycle()

    assert land["kind"] == "land"
    assert land["transition_seq"] == 4
    assert land["evidence_ref"] == "ledger://receipts/rcpt-land-1"
    assert {:ok, receipt} = Store.fetch_receipt(store, land["collapse_receipt_id"])
    assert receipt["tool"] == "spacetime.collapse"
    assert receipt["outcome"] == "land"
    assert Store.field_status(store, lifecycle_field(store, land), Machine.state(machine)) == "frozen"

    assert gate["kind"] == "gate"
    assert gate["transition_seq"] == 2
    assert gate["question"] == "Ship it?"
    assert Store.collapse_for(store, "g/n", "gate") == gate
  end

  defp lifecycle_field(store, collapse) do
    {:ok, field} = Store.fetch_assembly(store, collapse["assembly_id"])
    field
  end

  test "lifecycle: assembled → gated → gate-collapse → landed with land-collapse, statuses derived (§2.2)" do
    %{store: store, gate_field: gate_field, land_field: land_field} = lifecycle()
    assert Store.field_status(store, gate_field) == "gate_collapsed"
    assert Store.field_status(store, land_field) == "land_collapsed"
    assert Store.field_status(store, land_field, "landed") == "frozen"

    fresh = assemble!("g/other", [["g/other", 1]], view(base_candidates("g/other", 1), 1))
    assert Store.field_status(store, fresh) == "provisional"
  end

  test "collapse refusals: unrecorded field, bad evidence ref, duplicate collapse (I4/I5, §12)" do
    %{store: store, land_field: field} = lifecycle()

    ghost = assemble!("g/ghost", [["g/ghost", 1]], view(base_candidates("g/ghost", 1), 1))

    assert {:refusal, "field_not_recorded"} =
             Store.collapse_at_gate(store, ghost, %{"seq" => 1, "question" => "q"}, "rcpt-x")

    assert {:refusal, "bad_evidence_ref"} =
             Store.collapse_at_land(
               store,
               field,
               %{"seq" => 9, "evidence_ref" => "sha256:not-a-receipt"},
               current_view(field, %{"g/n" => 4}),
               counts("g/n", 4),
               "rcpt-y"
             )

    assert {:refusal, "duplicate_collapse"} =
             Store.collapse_at_gate(store, lifecycle_gate_field(store), %{"seq" => 2, "question" => "Ship it?"}, "rcpt-z")
  end

  defp lifecycle_gate_field(store) do
    {:ok, field} =
      Store.fetch_assembly(store, Store.collapse_for(store, "g/n", "gate")["assembly_id"])

    field
  end

  # ------------------------------------------------------------------
  # S4 — Coupling propagation [PROPOSED]

  defp coupled_store do
    shared = ref("receipt", "rcpt-shared")
    pred_history = ref("ledger_row", "continuum_transitions/g/p@2")

    field_for = fn node, extra_ref, kind ->
      extra =
        if extra_ref do
          [cand("evidence/shared", "evidence", "shared", extra_ref)]
        else
          []
        end

      _ = kind
      assemble!(node, [[node, 1], ["g/p", 2]], view(base_candidates(node, 1) ++ extra, 1))
    end

    fa = field_for.("g/a", shared, "receipt")
    fb = field_for.("g/b", shared, "receipt")
    fl = field_for.("g/l", shared, "receipt")
    fp = field_for.("g/a2", pred_history, "ledger")

    store =
      Enum.reduce([fa, fb, fl, fp], Store.new(), fn f, s ->
        {:inserted, s} = Store.record_assembly(s, f)
        s
      end)

    %{store: store, shared: shared, pred_history: pred_history, fa: fa, fb: fb, fl: fl, fp: fp}
  end

  test "S4: superseding a shared receipt marks every non-landed dependent, never the landed one; marked fields go stale" do
    %{store: store, shared: shared, fa: fa, fb: fb} = coupled_store()

    change = %{
      "provenance_ref" => shared,
      "change_kind" => "receipt_superseded",
      "detected_at_cut" => [["g/a", 1], ["g/b", 1], ["g/l", 1]]
    }

    assert {:ok, store, marks} = Coupling.propagate_change(store, change, ["g/l"])
    marked = Enum.map(marks, & &1["node_id"]) |> Enum.sort()
    assert marked == ["g/a", "g/b"]
    assert Store.marks_for(store, "g/l") == []
    assert Enum.all?(marks, &(&1["change_kind"] == "receipt_superseded"))

    # (iii) every marked node's previously designated field now
    # evaluates stale under §3 (the shared component is superseded).
    for field <- [fa, fb] do
      cv =
        current_view(field, %{"g/a" => 1, "g/b" => 1, "g/p" => 2}, %{
          "evidence/shared" => %{"superseded" => true}
        })

      refute Kernel.current?(field, cv)
    end
  end

  test "S4 (repropose leg): a predecessor REPROPOSE marks dependents of the predecessor's history ref" do
    %{store: store, pred_history: pred_history} = coupled_store()

    change = %{
      "provenance_ref" => pred_history,
      "change_kind" => "repropose",
      "detected_at_cut" => [["g/a2", 1], ["g/p", 3]]
    }

    assert {:ok, _store, marks} = Coupling.propagate_change(store, change, [])
    assert Enum.map(marks, & &1["node_id"]) == ["g/a2"]
    assert hd(marks)["change_kind"] == "repropose"
  end

  test "coupling relation: shared provenance couples; disjoint fields do not (§7.1)" do
    %{fa: fa, fb: fb} = coupled_store()
    assert Coupling.shares(fa, fb) != []
    assert Coupling.coupled?(fa, fb)

    other = assemble!("g/z", [["g/z", 1]], view(base_candidates("g/z", 1), 1))
    refute Coupling.coupled?(fa, other)
    assert Coupling.coupled?(fa, other, MapSet.new([{"g/z", "g/a"}]))
  end

  # ------------------------------------------------------------------
  # S5 — Settled requires reconciled prefix [PROPOSED]

  test "S5: no land collapse cites a divergent/unknown field, or one whose counts disagree" do
    divergent = assemble!("g/d", [["g/d", 1]], view(base_candidates("g/d", 1), 1, "divergent"))
    store = Store.new()
    {:inserted, store} = Store.record_assembly(store, divergent)
    store = Store.seed_receipt(store, "rcpt-e", "t", "pass", "d")

    assert {:refusal, "not_settled"} =
             Store.collapse_at_land(
               store,
               divergent,
               %{"seq" => 1, "evidence_ref" => "ledger://receipts/rcpt-e"},
               current_view(divergent, %{"g/d" => 1}),
               counts("g/d", 1),
               "rcpt-c"
             )

    ok_field = assemble!("g/e", [["g/e", 1]], view(base_candidates("g/e", 1), 1))
    {:inserted, store} = Store.record_assembly(store, ok_field)

    disagreeing = %{"g/e" => %{"history" => 1, "ledger" => 1, "flow" => 0}}
    refute Kernel.settled?(ok_field, disagreeing)

    assert {:refusal, "not_settled"} =
             Store.collapse_at_land(
               store,
               ok_field,
               %{"seq" => 1, "evidence_ref" => "ledger://receipts/rcpt-e"},
               current_view(ok_field, %{"g/e" => 1}),
               disagreeing,
               "rcpt-c2"
             )

    # And a stale field is refused before settlement is even asked.
    stale_view = current_view(ok_field, %{"g/e" => 2})

    assert {:refusal, "stale_field"} =
             Store.collapse_at_land(
               store,
               ok_field,
               %{"seq" => 1, "evidence_ref" => "ledger://receipts/rcpt-e"},
               stale_view,
               counts("g/e", 1),
               "rcpt-c3"
             )
  end

  # ------------------------------------------------------------------
  # S6 — Decay and re-assembly [PROPOSED]

  test "S6: decay report fires the right causes and age; re-assembly reads only the new cut; old field unchanged" do
    field =
      assemble!("g/n", [["g/n", 1], ["g/p", 2]], view(base_candidates("g/n", 1), 1))

    store = Store.new()
    {:inserted, store} = Store.record_assembly(store, field)
    before = Kernel.canonical_field(field)

    # Advance the coupled predecessor by one transition.
    cv = current_view(field, %{"g/n" => 1, "g/p" => 3})
    report = Kernel.decay_report(field, [["g/n", 1], ["g/p", 3]], cv)
    assert report["age_transitions"] == 1
    assert report["verdict"] == "stale"
    assert report["superseded_components"] == []
    assert report["unreconciled_inputs"] == false

    # Re-assemble at the new cut, from the record at that cut only.
    new_field =
      assemble!("g/n", [["g/n", 1], ["g/p", 3]], view(base_candidates("g/n", 1), 1))

    assert new_field["assembly_id"] != field["assembly_id"]

    for comp <- new_field["components"] do
      # No component's provenance is the old field artefact itself
      # (decision-trace citations in group (b) excepted — none here).
      refute comp["provenance"]["id"] == field["assembly_id"]
    end

    {:inserted, store} = Store.record_assembly(store, new_field)
    {:ok, old} = Store.fetch_assembly(store, field["assembly_id"])
    assert Kernel.canonical_field(old) == before
  end

  test "decay verdicts (§9.1): current, stale on reconciliation change, decayed on mandatory supersession — and on admissibility failure at the current cut" do
    field = assemble!("g/n", [["g/n", 1]], view(base_candidates("g/n", 1), 1))

    assert Kernel.decay_report(field, [["g/n", 1]], current_view(field, %{"g/n" => 1}))["verdict"] ==
             "current"

    recon_changed =
      field
      |> current_view(%{"g/n" => 1})
      |> Map.put("reconciliation", "divergent")

    report = Kernel.decay_report(field, [["g/n", 1]], recon_changed)
    assert report["verdict"] == "stale"
    assert report["unreconciled_inputs"] == true

    mandatory_gone =
      current_view(field, %{"g/n" => 1}, %{
        "ledger/g/n/history" => %{"superseded" => true}
      })

    report = Kernel.decay_report(field, [["g/n", 1]], mandatory_gone)
    assert report["verdict"] == "decayed"
    assert report["superseded_components"] == ["ledger/g/n/history"]

    # The full §9.1 leg the Rattle kernel defers: a *non-mandatory*
    # component superseded means the field would fail admissibility
    # (§5.4(v)) at the current cut — decayed, not merely stale.
    with_skill =
      assemble!(
        "g/n",
        [["g/n", 1]],
        view(base_candidates("g/n", 1) ++ [cand("skill/s1", "skill", "s1", ref("artefact", "skill:s1"))], 1)
      )

    skill_gone =
      current_view(with_skill, %{"g/n" => 1}, %{"skill/s1" => %{"superseded" => true}})

    assert Kernel.decay_report(with_skill, [["g/n", 1]], skill_gone)["verdict"] == "decayed"

    unresolved =
      current_view(field, %{"g/n" => 1}, %{
        "constraint/task" => %{"resolves" => false}
      })

    assert Kernel.decay_report(field, [["g/n", 1]], unresolved)["verdict"] == "decayed"
  end

  # ------------------------------------------------------------------
  # S7 — Landed field frozen [PROPOSED]

  test "S7: coupling changes touching a frozen field change nothing about it and mark only non-landed dependents" do
    %{store: store, machine: machine, land_field: field, land_collapse: collapse} = lifecycle()

    # A second, non-landed node whose field cites the same task ref.
    task_ref = ref("artefact", "task:g/n")
    other = assemble!("g/m", [["g/m", 1]], view(base_candidates("g/m", 1) ++ [cand("evidence/task", "evidence", "task", task_ref)], 1))
    {:inserted, store} = Store.record_assembly(store, other)

    field_before = Kernel.canonical_field(field)
    history_before = Machine.history(machine)

    for kind <- ["repropose", "receipt_superseded", "constraint_changed"] do
      change = %{
        "provenance_ref" => task_ref,
        "change_kind" => kind,
        "detected_at_cut" => [["g/m", 1], ["g/n", 4]]
      }

      assert {:ok, store_after, marks} = Coupling.propagate_change(store, change, ["g/n"])
      assert Enum.map(marks, & &1["node_id"]) == ["g/m"]
      assert Store.marks_for(store_after, "g/n") == []
    end

    {:ok, frozen} = Store.fetch_assembly(store, field["assembly_id"])
    assert Kernel.canonical_field(frozen) == field_before
    assert Store.fetch_collapse(store, collapse["collapse_id"]) == {:ok, collapse}
    assert Machine.history(machine) == history_before
    assert Store.field_status(store, field, "landed") == "frozen"
  end

  test "landed-final boundary: the phase machine refuses every event out of landed, so no later collapse can be keyed" do
    %{machine: machine} = lifecycle()

    for event <- Machine.events() do
      assert Machine.send(machine, %{"type" => event, "at" => "t9"}) == :refused
    end
  end

  # ------------------------------------------------------------------
  # S8 — Continuum-agnostic application [PROPOSED]

  test "S8: S1–S3 scoped to a data-mesh graph and an event-currents graph, five kinds only" do
    mesh_node = "data-mesh/widget/release-dataset-v1"
    cert = ref("receipt", "rcpt-certify-1")
    schema = ref("artefact", "schema:widget/dataset-v1")

    mesh_cands =
      base_candidates(mesh_node, 2) ++
        [
          cand("evidence/certify", "evidence", "certify", cert),
          cand("constraint/schema", "constraint", "schema", schema)
        ]

    currents_node = "event-currents/stream/epoch-consumer-1"
    checkpoint = ref("receipt", "rcpt-checkpoint-1")
    position = ref("flow_event", "checkpoint:event-currents/stream@7")

    currents_cands =
      base_candidates(currents_node, 2) ++
        [
          cand("evidence/checkpoint", "evidence", "checkpoint", checkpoint),
          cand("flow/last-checkpoint", "flow", "last-checkpoint", position)
        ]

    for {node, cands} <- [{mesh_node, mesh_cands}, {currents_node, currents_cands}] do
      v = view(cands, 2)
      field = assemble!(node, [[node, 2]], v)

      # S1 scoped: determinism.
      assert {:ok, rerun} = Kernel.assemble(node, [[node, 2]], params(), v)
      assert rerun["assembly_id"] == field["assembly_id"]

      # S2 scoped: provenance resolves by construction of the view;
      # kinds are exactly the five.
      assert Enum.all?(field["components"], &(&1["kind"] in Kernel.component_kinds()))

      # S3 scoped: a gate collapse keyed to a GATE seq, question verbatim.
      store = Store.new()
      {:inserted, store} = Store.record_assembly(store, field)

      assert {:ok, _store, collapse} =
               Store.collapse_at_gate(store, field, %{"seq" => 2, "question" => "Approve?"}, "rcpt-g")

      assert collapse["question"] == "Approve?"
      assert collapse["assembly_id"] == field["assembly_id"]
    end

    # The mesh certifier receipt and the currents checkpoint receipt
    # appear as group (a) evidence; the checkpoint position as
    # group (c) flow (§10).
    mesh_field = assemble!(mesh_node, [[mesh_node, 2]], view(mesh_cands, 2))
    assert Enum.any?(mesh_field["components"], &(&1["component_id"] == "evidence/certify" and &1["kind"] == "evidence"))

    currents_field = assemble!(currents_node, [[currents_node, 2]], view(currents_cands, 2))
    assert Enum.any?(currents_field["components"], &(&1["component_id"] == "evidence/checkpoint" and &1["kind"] == "evidence"))
    assert Enum.any?(currents_field["components"], &(&1["component_id"] == "flow/last-checkpoint" and &1["kind"] == "flow"))
  end

  # Facade smoke: the public surface delegates to the same cores.
  test "facade delegates assemble / settled? / decay_report" do
    v = view(base_candidates("g/n", 1), 1)
    assert {:ok, field} = Spacetime.assemble("g/n", [["g/n", 1]], params(), v)
    assert Spacetime.settled?(field, counts("g/n", 1))
    assert Spacetime.decay_report(field, [["g/n", 1]], current_view(field, %{"g/n" => 1}))["verdict"] == "current"
    assert Spacetime.collapse_receipt_id("g/n", 4, "land") == "spacetime-g-n-4-land"
  end
end
