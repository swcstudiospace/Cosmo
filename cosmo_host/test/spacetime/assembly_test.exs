defmodule CosmoHost.Spacetime.AssemblyTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Spacetime.{Assembly, Canonical}

  # The §4.2 normative vector, verbatim from the SPEC: assembling
  # the fixture must reproduce the field's canonical form and its
  # assembly_id exactly. This is the conformance anchor for the
  # whole twin (SPEC §14, S1/S2).
  @vector_field_json ~s|{"assembly_version":"1.0.0","components":[{"component_id":"ledger/g/n/history","key":"g/n","kind":"ledger","provenance":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"},"source_seq":1,"superseded_by":null,"value_ref":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"}},{"component_id":"constraint/task","key":"task","kind":"constraint","provenance":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"},"source_seq":0,"superseded_by":null,"value_ref":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"}}],"cut":[["g/n",1]],"cut_hash":"sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57","decision_trace":[],"graph_id":"g","node_id":"g/n","params_hash":"sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5","reconciliation":"reconciled","reconciliation_detail":{"flow":1,"history":1,"ledger":1}}|

  defp ref(kind, id, hash_hex) do
    %{"kind" => kind, "id" => id, "hash" => "sha256:" <> hash_hex}
  end

  defp candidate(component_id, kind, key, artefact_ref, source_seq, tokens, opts \\ []) do
    %{
      "component_id" => component_id,
      "kind" => kind,
      "key" => key,
      "value_ref" => artefact_ref,
      "provenance" => artefact_ref,
      "source_seq" => source_seq,
      "tokens" => tokens,
      "mandatory" => Keyword.get(opts, :mandatory, false),
      "provenance_resolves" => Keyword.get(opts, :resolves, true),
      "superseded_at_cut" => Keyword.get(opts, :superseded, false)
    }
  end

  defp params(budget \\ 4096) do
    %{
      "token_budget" => budget,
      "component_priorities" => %{
        "constraint" => 60,
        "evidence" => 40,
        "flow" => 30,
        "ledger" => 50,
        "skill" => 20
      },
      "assembly_version" => "1.0.0"
    }
  end

  defp view(candidates, mandatory_ids, overrides \\ %{}) do
    Map.merge(
      %{
        candidates: candidates,
        mandatory_ids: mandatory_ids,
        reconciliation: "reconciled",
        reconciliation_detail: nil
      },
      overrides
    )
  end

  test "§4.2 normative vector: the fixture assembles to the SPEC's field, byte for byte" do
    history_ref =
      ref(
        "ledger_row",
        "continuum_transitions/g/n@1",
        "eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079"
      )

    task_ref =
      ref(
        "artefact",
        "task:g/n",
        "f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12"
      )

    # Token estimates are view-side admission facts (§5.1); the SPEC
    # does not publish the fixture's, and they never enter the field.
    candidates = [
      candidate("ledger/g/n/history", "ledger", "g/n", history_ref, 1, 120, mandatory: true),
      candidate("constraint/task", "constraint", "task", task_ref, 0, 300, mandatory: true)
    ]

    view =
      view(candidates, ["ledger/g/n/history", "constraint/task"], %{
        reconciliation_detail: %{"history" => 1, "ledger" => 1, "flow" => 1}
      })

    assert {:ok, field} = Assembly.assemble("g/n", "g", [["g/n", 1]], params(), view)

    assert field["assembly_id"] ==
             "sha256:863d9c685953ee3f037dc2f4c97db556fc5ba89d85ff551c0fbbb16f63f6f9eb"

    assert field["cut_hash"] ==
             "sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57"

    assert field["params_hash"] ==
             "sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5"

    assert field["status"] == "provisional"
    assert field["decision_trace"] == []
    assert Canonical.encode(Map.drop(field, ["assembly_id", "status"])) == @vector_field_json
  end

  test "canonical cut and params hashes match the SPEC's worked values" do
    assert Canonical.cut_hash([["g/n", 1]]) ==
             "sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57"

    assert Canonical.params_hash(params()) ==
             "sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5"

    # The fixture's artefact hashes are sha256 of the id strings (§4.2).
    assert Canonical.hash_raw("continuum_transitions/g/n@1") ==
             "sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079"

    assert Canonical.hash_raw("task:g/n") ==
             "sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12"
  end

  test "a missing mandatory component refuses the assembly outright" do
    artefact = ref("artefact", "task:g/n", String.duplicate("a", 64))
    candidates = [candidate("constraint/task", "constraint", "task", artefact, 0, 10)]

    assert {:refusal, "missing_mandatory"} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view(candidates, ["ledger/g/n/history"])
             )
  end

  test "a superseded or unresolving mandatory component is missing for admissibility" do
    artefact = ref("ledger_row", "continuum_transitions/g/n@1", String.duplicate("b", 64))

    superseded = [
      candidate("ledger/g/n/history", "ledger", "g/n", artefact, 1, 10,
        mandatory: true,
        superseded: true
      )
    ]

    assert {:refusal, "missing_mandatory"} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view(superseded, ["ledger/g/n/history"])
             )

    unresolving = [
      candidate("ledger/g/n/history", "ledger", "g/n", artefact, 1, 10,
        mandatory: true,
        resolves: false
      )
    ]

    assert {:refusal, "missing_mandatory"} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view(unresolving, ["ledger/g/n/history"])
             )
  end

  test "mandatory components alone exceeding the budget refuse as budget_below_mandatory" do
    artefact = ref("ledger_row", "continuum_transitions/g/n@1", String.duplicate("c", 64))

    candidates = [
      candidate("ledger/g/n/history", "ledger", "g/n", artefact, 1, 5000, mandatory: true)
    ]

    assert {:refusal, "budget_below_mandatory"} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(4096),
               view(candidates, ["ledger/g/n/history"])
             )
  end

  test "eviction drops the lowest-weight admitted optional to fit a heavier incoming one" do
    mandatory =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("d", 64)),
        1,
        100,
        mandatory: true
      )

    light =
      candidate(
        "skill/light",
        "skill",
        "light",
        ref("artefact", "light", String.duplicate("e", 64)),
        0,
        300
      )

    heavy =
      candidate(
        "constraint/heavy",
        "constraint",
        "heavy",
        ref("artefact", "heavy", String.duplicate("f", 64)),
        0,
        300
      )

    # Budget 500: mandatory 100 + skill 300 admitted (400); the
    # constraint candidate (weight 60) does not fit until the skill
    # component (weight 20, strictly lower) is evicted.
    assert {:ok, field} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(500),
               view([mandatory, light, heavy], ["ledger/m"])
             )

    ids = Enum.map(field["components"], & &1["component_id"])
    assert ids == ["ledger/m", "constraint/heavy"]

    assert [%{"component_id" => "skill/light", "entry_kind" => "evicted"}] =
             field["decision_trace"]

    # Field components carry the §2.1 shape: no token estimates.
    assert Enum.all?(field["components"], &(not Map.has_key?(&1, "tokens")))
    assert Enum.all?(field["components"], &(&1["superseded_by"] == nil))
  end

  test "a late-group mandatory is seated before optionals: the field never exceeds the budget" do
    # The task component is mandatory and rides in the LAST group
    # (constraint). An evidence optional of the same size is
    # considered first by group order; under single-pass admission
    # it would take 300 of the 500 budget and the mandatory would
    # then be admitted unconditionally on top (600 > 500). Seating
    # mandatories first refuses the optional instead.
    task =
      candidate(
        "constraint/task",
        "constraint",
        "task",
        ref("artefact", "task", String.duplicate("1", 64)),
        0,
        300,
        mandatory: true
      )

    bulk =
      candidate(
        "evidence/bulk",
        "evidence",
        "bulk",
        ref("ledger_row", "bulk", String.duplicate("2", 64)),
        1,
        300
      )

    assert {:ok, field} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(500),
               view([bulk, task], ["constraint/task"])
             )

    assert Enum.map(field["components"], & &1["component_id"]) == ["constraint/task"]

    assert [%{"component_id" => "evidence/bulk", "entry_kind" => "not_admitted"}] =
             field["decision_trace"]
  end

  test "a multi-component eviction traces its entries in eviction order" do
    mandatory =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("d", 64)),
        1,
        100,
        mandatory: true
      )

    low =
      candidate(
        "skill/low",
        "skill",
        "low",
        ref("artefact", "low", String.duplicate("3", 64)),
        0,
        100
      )

    mid =
      candidate(
        "flow/mid",
        "flow",
        "mid",
        ref("artefact", "mid", String.duplicate("4", 64)),
        0,
        100
      )

    heavy =
      candidate(
        "constraint/heavy",
        "constraint",
        "heavy",
        ref("artefact", "heavy", String.duplicate("5", 64)),
        0,
        250
      )

    # Budget 400: mandatory 100 + flow/mid 100 (weight 30) +
    # skill/low 100 (weight 20) = 300; heavy (250, weight 60)
    # needs 150 freed — both optionals are evicted, lowest weight
    # first: skill/low, then flow/mid.
    assert {:ok, field} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(400),
               view([mandatory, low, mid, heavy], ["ledger/m"])
             )

    evicted = Enum.map(field["decision_trace"], & &1["component_id"])
    assert evicted == ["skill/low", "flow/mid"]
    assert Enum.map(field["components"], & &1["component_id"]) == ["ledger/m", "constraint/heavy"]
  end

  test "an optional that cannot fit and cannot evict is traced not_admitted; the field still assembles" do
    mandatory =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("1", 64)),
        1,
        100,
        mandatory: true
      )

    strong =
      candidate(
        "evidence/strong",
        "evidence",
        "strong",
        ref("artefact", "strong", String.duplicate("2", 64)),
        0,
        300
      )

    weak =
      candidate(
        "skill/weak",
        "skill",
        "weak",
        ref("artefact", "weak", String.duplicate("3", 64)),
        0,
        300
      )

    assert {:ok, field} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(500),
               view([mandatory, strong, weak], ["ledger/m"])
             )

    # Components ride in §5.3 group order: evidence precedes ledger.
    ids = Enum.map(field["components"], & &1["component_id"])
    assert ids == ["evidence/strong", "ledger/m"]

    assert [%{"component_id" => "skill/weak", "entry_kind" => "not_admitted"}] =
             field["decision_trace"]
  end

  test "unresolved or superseded optionals are never admitted (I2, §5.4(v))" do
    mandatory =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("4", 64)),
        1,
        100,
        mandatory: true
      )

    ghost =
      candidate(
        "evidence/ghost",
        "evidence",
        "ghost",
        ref("artefact", "ghost", String.duplicate("5", 64)),
        0,
        10,
        resolves: false
      )

    stale =
      candidate(
        "evidence/stale",
        "evidence",
        "stale",
        ref("artefact", "stale", String.duplicate("6", 64)),
        0,
        10,
        superseded: true
      )

    assert {:ok, field} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view([mandatory, ghost, stale], ["ledger/m"])
             )

    assert Enum.map(field["components"], & &1["component_id"]) == ["ledger/m"]

    assert Enum.map(field["decision_trace"], & &1["component_id"]) |> Enum.sort() == [
             "evidence/ghost",
             "evidence/stale"
           ]

    assert Enum.all?(field["decision_trace"], &(&1["entry_kind"] == "not_admitted"))
  end

  test "malformed inputs are refused as invalid, never assembled" do
    assert {:error, :invalid_input} =
             Assembly.assemble("g/n", "g", [["g/n", 1]], %{"token_budget" => 1}, view([], []))

    assert {:error, :invalid_input} =
             Assembly.assemble("g/n", "g", "not-a-cut", params(), view([], []))

    bad = %{"kind" => "ledger"}

    assert {:error, :invalid_input} =
             Assembly.assemble("g/n", "g", [["g/n", 1]], params(), view([bad], []))

    # A candidate whose ref fields are present but not binaries
    # (an integer hash) is malformed, not a crash inside the
    # canonical encoder.
    good =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("d", 64)),
        1,
        100,
        mandatory: true
      )

    corrupt = %{good | "value_ref" => %{good["value_ref"] | "hash" => 42}}

    assert {:error, :invalid_input} =
             Assembly.assemble("g/n", "g", [["g/n", 1]], params(), view([corrupt], ["ledger/m"]))

    # A duplicated component_id is malformed: ids are identities.
    assert {:error, :invalid_input} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view([good, good], ["ledger/m"])
             )

    # A ref carrying keys beyond kind/id/hash is not the §2.1 ref
    # shape (field components copy refs verbatim).
    wide = %{good | "value_ref" => Map.put(good["value_ref"], "extra", "x")}

    assert {:error, :invalid_input} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(),
               view([wide], ["ledger/m"])
             )
  end

  test "mandatory status comes from mandatory_ids alone, never the candidate's own flag" do
    # The flag says optional; the view's designation says
    # mandatory. The designation governs: at budget 200 the
    # component alone exceeds it, which is budget_below_mandatory
    # — under flag-based admission it would have assembled as an
    # optional that merely does not fit.
    designated =
      candidate(
        "ledger/m",
        "ledger",
        "m",
        ref("ledger_row", "m", String.duplicate("d", 64)),
        1,
        300
      )

    assert {:refusal, "budget_below_mandatory"} =
             Assembly.assemble(
               "g/n",
               "g",
               [["g/n", 1]],
               params(200),
               view([designated], ["ledger/m"])
             )
  end
end
