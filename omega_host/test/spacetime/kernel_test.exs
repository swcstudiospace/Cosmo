defmodule OmegaHost.Spacetime.KernelTest do
  @moduledoc """
  Unit tests for the pure kernel operations: assembly admission and
  budget (§5.3, with the D7 eviction reading), the named refusals
  (§12), admissibility (§5.4), candidate sets, cuts (§2), and the
  settled predicate (§8).
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Spacetime.{Canonical, Kernel}

  defp ref(kind, id), do: %{"kind" => kind, "id" => id, "hash" => Canonical.hash_raw(id)}

  defp cand(id, kind, key, opts \\ []) do
    r = ref(Keyword.get(opts, :ref_kind, "artefact"), Keyword.get(opts, :ref_id, "ref:" <> id))

    %{
      "component_id" => id,
      "kind" => kind,
      "key" => key,
      "value_ref" => r,
      "provenance" => r,
      "source_seq" => Keyword.get(opts, :source_seq, 0),
      "token_estimate" => Keyword.get(opts, :estimate, 10),
      "mandatory" => Keyword.get(opts, :mandatory, false),
      "provenance_resolves" => Keyword.get(opts, :resolves, true),
      "superseded_at_cut" => Keyword.get(opts, :superseded, false)
    }
  end

  defp mandatory_set(node \\ "g/n") do
    [
      cand("ledger/#{node}/history", "ledger", node,
        mandatory: true,
        ref_kind: "ledger_row",
        ref_id: "continuum_transitions/#{node}@1",
        source_seq: 1
      ),
      cand("constraint/task", "constraint", "task", mandatory: true, ref_id: "task:#{node}")
    ]
  end

  defp params(budget \\ 4096) do
    %{
      "assembly_version" => "1.0.0",
      "component_priorities" => %{
        "constraint" => 60,
        "evidence" => 40,
        "flow" => 30,
        "ledger" => 50,
        "skill" => 20
      },
      "token_budget" => budget
    }
  end

  defp with_estimates(cands, estimate, extras) do
    Enum.map(cands, &Map.put(&1, "token_estimate", estimate)) ++ extras
  end

  defp view(candidates, reconciliation \\ "reconciled") do
    %{
      "candidates" => candidates,
      "reconciliation" => reconciliation,
      "reconciliation_detail" =>
        if(reconciliation == "reconciled", do: %{"history" => 1, "ledger" => 1, "flow" => 1})
    }
  end

  test "cuts sort by node, dedupe to the greatest seq, and compare component-wise" do
    assert Kernel.sort_cut([["g/b", 1], ["g/a", 2], ["g/b", 3]]) == [["g/a", 2], ["g/b", 3]]
    assert Kernel.cut_seq([["g/a", 2]], "g/missing") == 0
    assert Kernel.cut_leq([["g/a", 1]], [["g/a", 2], ["g/b", 1]])
    refute Kernel.cut_leq([["g/a", 3]], [["g/a", 2]])
  end

  test "assembly is deterministic: same view, cut and params — byte-identical field (I3)" do
    v = view(mandatory_set() ++ [cand("skill/s1", "skill", "s1")])
    assert {:ok, f1} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
    assert {:ok, f2} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
    assert Kernel.canonical_field(f1) == Kernel.canonical_field(f2)
    assert f1["assembly_id"] == f2["assembly_id"]
    assert f1["assembly_id"] == Kernel.assembly_id(f1)
  end

  test "components land in the fixed §5.3 group order, component_id order within a group" do
    v =
      view(
        mandatory_set() ++
          [
            cand("skill/zeta", "skill", "zeta"),
            cand("evidence/e1", "evidence", "e1"),
            cand("skill/alpha", "skill", "alpha"),
            cand("flow/f1", "flow", "f1")
          ]
      )

    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)

    assert Enum.map(field["components"], & &1["component_id"]) == [
             "evidence/e1",
             "ledger/g/n/history",
             "flow/f1",
             "skill/alpha",
             "skill/zeta",
             "constraint/task"
           ]
  end

  test "no mandatory component in the record is a named missing_mandatory refusal (§12)" do
    v = view([cand("skill/s1", "skill", "s1")])
    assert {:refusal, "missing_mandatory"} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
  end

  test "a mandatory component superseded at the cut refuses the assembly (§5.3/§5.4)" do
    cands =
      mandatory_set()
      |> List.update_at(0, &Map.put(&1, "superseded_at_cut", true))

    assert {:refusal, "missing_mandatory"} =
             Kernel.assemble("g/n", [["g/n", 1]], params(), view(cands))
  end

  test "mandatory components that cannot fit the budget refuse budget_below_mandatory (§5.3)" do
    cands =
      mandatory_set()
      |> Enum.map(&Map.put(&1, "token_estimate", 3000))

    assert {:refusal, "budget_below_mandatory"} =
             Kernel.assemble("g/n", [["g/n", 1]], params(4096), view(cands))
  end

  test "non-resolving and superseded optionals are not admitted, and the trace says why (§5.3)" do
    cands =
      mandatory_set() ++
        [
          cand("skill/gone", "skill", "gone", resolves: false),
          cand("skill/old", "skill", "old", superseded: true),
          cand("skill/ok", "skill", "ok")
        ]

    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(), view(cands))
    ids = Enum.map(field["components"], & &1["component_id"])
    assert "skill/ok" in ids
    refute "skill/gone" in ids
    refute "skill/old" in ids

    trace = Map.new(field["decision_trace"], &{&1["component_id"], &1["entry_kind"]})
    assert trace["skill/gone"] == "not_admitted"
    assert trace["skill/old"] == "not_admitted"
  end

  test "eviction removes strictly-lower-weight optionals, lowest weight first (D7)" do
    # Admission runs in group order (§5.3), so eviction pressure comes
    # from a later group: budget 100, mandatory 20, flow (group c,
    # w30, est 50) admitted, then constraint (group e, w60, est 50)
    # overflows — the lower-weight flow component is evicted.
    cands =
      with_estimates(mandatory_set(), 10, [
        cand("flow/big", "flow", "big", estimate: 50),
        cand("constraint/policy", "constraint", "policy", estimate: 50)
      ])

    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(100), view(cands))
    ids = Enum.map(field["components"], & &1["component_id"])
    assert "constraint/policy" in ids
    refute "flow/big" in ids
    assert Enum.any?(field["decision_trace"], &(&1["entry_kind"] == "evicted" and &1["component_id"] == "flow/big"))
  end

  test "eviction ties break by the lexicographically largest component_id first (D7)" do
    # Budget 100: mandatory 20; two skills (w20, est 30 each) admitted
    # in group order (spent 80); a constraint optional (w60, est 40)
    # needs room: evict the largest component_id first — skill/zzz —
    # freeing 30 (80-30+40=90 fits). Evicting either skill alone
    # would fit, so exactly one victim proves the tie direction.
    cands =
      with_estimates(mandatory_set(), 10, [
        cand("skill/aaa", "skill", "aaa", estimate: 30),
        cand("skill/zzz", "skill", "zzz", estimate: 30),
        cand("constraint/policy", "constraint", "policy", estimate: 40)
      ])

    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(100), view(cands))
    ids = Enum.map(field["components"], & &1["component_id"])
    assert "constraint/policy" in ids
    assert "skill/aaa" in ids
    refute "skill/zzz" in ids
  end

  test "a heavier incoming component that cannot fit even after evicting all lighter optionals is not admitted (D7)" do
    # evidence (w40, est 10) is admitted in group order; the incoming
    # constraint (w60, est 95) may evict it (40 < 60) but still does
    # not fit — so it is not admitted and the evidence stays.
    cands =
      with_estimates(mandatory_set(), 10, [
        cand("evidence/tiny", "evidence", "tiny", estimate: 10),
        cand("constraint/huge", "constraint", "huge", estimate: 95)
      ])

    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(100), view(cands))
    ids = Enum.map(field["components"], & &1["component_id"])
    assert "evidence/tiny" in ids
    refute "constraint/huge" in ids
    assert Enum.any?(field["decision_trace"], &(&1["entry_kind"] == "not_admitted" and &1["component_id"] == "constraint/huge"))
  end

  test "mandatory components are never evicted, whatever the pressure" do
    cands =
      with_estimates(mandatory_set(), 45, [
        cand("constraint/policy", "constraint", "policy", estimate: 45)
      ])

    # spent after mandatory = 90; the constraint optional (w60) cannot
    # evict the ledger mandatory (w50 < 60 but mandatory) — refused
    # admission, mandatory intact.
    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(100), view(cands))
    ids = Enum.map(field["components"], & &1["component_id"])
    assert "ledger/g/n/history" in ids
    assert "constraint/task" in ids
    refute "constraint/policy" in ids
  end

  test "admissibility (§5.4): a produced field is admissible; a tampered one is not" do
    v = view(mandatory_set() ++ [cand("skill/s1", "skill", "s1")])
    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
    assert Kernel.admissible?(field, v, params())

    tampered = Map.put(field, "reconciliation", "unknown")
    refute Kernel.admissible?(tampered, v, params())

    no_provenance =
      Map.update!(field, "components", fn comps ->
        List.update_at(comps, 0, &Map.put(&1, "provenance", nil))
      end)

    refute Kernel.admissible?(no_provenance, v, params())
  end

  test "candidate sets carry admissible assemblies explicitly and dedupe by assembly_id (§5.4)" do
    v = view(mandatory_set())
    assert {:ok, f1} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
    assert {:ok, f2} = Kernel.assemble("g/n", [["g/n", 1]], params(8192), v)
    assert f1["assembly_id"] != f2["assembly_id"]

    set = [] |> Kernel.candidate_set_add(f1) |> Kernel.candidate_set_add(f2) |> Kernel.candidate_set_add(f1)
    assert Enum.map(set, & &1["assembly_id"]) == [f1["assembly_id"], f2["assembly_id"]]
  end

  test "settled (§8): reconciled status plus agreeing counts over the exact cut" do
    v = view(mandatory_set())
    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(), v)
    counts = %{"g/n" => %{"history" => 1, "ledger" => 1, "flow" => 1}}
    assert Kernel.settled?(field, counts)

    refute Kernel.settled?(field, %{"g/n" => %{"history" => 1, "ledger" => 1, "flow" => 0}})
    refute Kernel.settled?(field, %{})

    assert {:ok, divergent} = Kernel.assemble("g/n", [["g/n", 1]], params(), view(mandatory_set(), "divergent"))
    refute Kernel.settled?(divergent, counts)
  end
end
