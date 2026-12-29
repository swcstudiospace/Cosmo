defmodule CosmoHost.Spacetime.StoreTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Spacetime.Store

  defp artefact_ref(id \\ "continuum_transitions/g/n@1") do
    %{"kind" => "ledger", "id" => id, "hash" => "sha256:" <> String.duplicate("a", 64)}
  end

  defp field(overrides \\ %{}) do
    Map.merge(
      %{
        "assembly_id" => "sha256:" <> String.duplicate("b", 64),
        "graph_id" => "g",
        "node_id" => "g/n",
        "cut" => [["g/n", 1]],
        "cut_hash" => "sha256:" <> String.duplicate("c", 64),
        "params_hash" => "sha256:" <> String.duplicate("d", 64),
        "assembly_version" => "1.0.0",
        "reconciliation" => "reconciled",
        "reconciliation_detail" => %{"history" => 1, "ledger" => 1, "flow" => 1},
        "components" => [
          %{
            "component_id" => "ledger/g/n/history",
            "kind" => "ledger",
            "key" => "g/n",
            "value_ref" => artefact_ref(),
            "provenance" => artefact_ref(),
            "source_seq" => 1,
            "superseded_by" => nil
          }
        ],
        "decision_trace" => []
      },
      overrides
    )
  end

  defp recorded_store(field \\ field()) do
    {:inserted, store} = Store.record_assembly(Store.new(), field)
    store
  end

  defp gate_view(question \\ "Ship it?") do
    %{
      transitions: %{
        {"g/n", 1} => %{"event" => "GATE", "question" => question, "evidence_ref" => nil}
      }
    }
  end

  test "record_assembly is insert-only and idempotent (I3, I8)" do
    store = Store.new()
    assert {:inserted, store} = Store.record_assembly(store, field())
    assert {:already_recorded, store} = Store.record_assembly(store, field())
    assert {:ok, _} = Store.fetch_assembly(store, field()["assembly_id"])
    assert Store.assemblies_for_node(store, "g/n") |> length() == 1
    assert Store.assemblies_for_node(store, "g/other") == []
  end

  test "collapse ids are the deterministic node@seq:kind form" do
    assert Store.collapse_id("g/n", 7, "gate") == "g/n@7:gate"
    assert Store.collapse_id("g/n", 7, "land") == "g/n@7:land"
  end

  test "gate collapse writes the receipt + row pair and derives gate_collapsed" do
    store = recorded_store()
    assert Store.field_status(store, field()) == "provisional"

    assert {:ok, store, record} =
             Store.collapse_at_gate(
               store,
               gate_view(),
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "stc-rcpt-1"
             )

    assert record["collapse_id"] == "g/n@1:gate"
    assert record["question"] == "Ship it?"
    assert record["evidence_ref"] == nil
    assert store.receipts["stc-rcpt-1"]["tool"] == "spacetime.collapse"
    assert store.receipts["stc-rcpt-1"]["outcome"] == "gate"
    assert Store.field_status(store, field()) == "gate_collapsed"

    assert {:refusal, "duplicate_collapse"} =
             Store.collapse_at_gate(
               store,
               gate_view(),
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "stc-rcpt-2"
             )
  end

  test "a receipt id reused for a different collapse is refused, never silently shared" do
    store = recorded_store()

    assert {:ok, store, _record} =
             Store.collapse_at_gate(
               store,
               gate_view(),
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "shared-id"
             )

    # A second, different field whose gate collapse reuses the
    # same caller-chosen receipt id: its receipt detail differs
    # (another assembly), so the write must refuse rather than
    # leave the new collapse citing the first collapse's receipt.
    other =
      field(%{"node_id" => "g/other", "assembly_id" => "sha256:" <> String.duplicate("9", 64)})

    {:inserted, store} = Store.record_assembly(store, other)

    other_view = %{
      transitions: %{
        {"g/other", 3} => %{"event" => "GATE", "question" => "Ship it?", "evidence_ref" => nil}
      }
    }

    assert {:refusal, "receipt_id_collision"} =
             Store.collapse_at_gate(
               store,
               other_view,
               other,
               %{"seq" => 3, "question" => "Ship it?"},
               "shared-id"
             )
  end

  test "gate collapse refusals: unrecorded field, missing transition, question mismatch (I4)" do
    assert {:refusal, "field_not_recorded"} =
             Store.collapse_at_gate(
               Store.new(),
               gate_view(),
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "r"
             )

    store = recorded_store()

    assert {:refusal, "no_such_transition"} =
             Store.collapse_at_gate(
               store,
               %{transitions: %{}},
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "r"
             )

    assert {:refusal, "question_mismatch"} =
             Store.collapse_at_gate(
               store,
               gate_view("Another?"),
               field(),
               %{"seq" => 1, "question" => "Ship it?"},
               "r"
             )
  end

  defp land_view(facts \\ %{"current" => true, "settled" => true}) do
    %{
      transitions: %{
        {"g/n", 2} => %{
          "event" => "LAND",
          "question" => nil,
          "evidence_ref" => "ledger://receipts/land-1"
        }
      },
      land_facts: facts
    }
  end

  defp land_field, do: field(%{"cut" => [["g/n", 2]]})

  test "land collapse happy path, then frozen once the node is landed" do
    store = recorded_store(land_field())

    assert {:ok, store, record} =
             Store.collapse_at_land(
               store,
               land_view(),
               land_field(),
               %{"seq" => 2, "evidence_ref" => "ledger://receipts/land-1"},
               "stc-rcpt-land"
             )

    assert record["collapse_id"] == "g/n@2:land"
    assert record["evidence_ref"] == "ledger://receipts/land-1"
    assert Store.field_status(store, land_field()) == "land_collapsed"
    assert Store.field_status(store, land_field(), "landed") == "frozen"
  end

  test "land collapse refusals fire in order: bad ref, stale field, unsettled field, evidence mismatch" do
    store = recorded_store(land_field())

    assert {:refusal, "bad_evidence_ref"} =
             Store.collapse_at_land(
               store,
               land_view(),
               land_field(),
               %{"seq" => 2, "evidence_ref" => "https://example.com/x"},
               "r"
             )

    assert {:refusal, "evidence_mismatch"} =
             Store.collapse_at_land(
               store,
               land_view(),
               land_field(),
               %{"seq" => 2, "evidence_ref" => "ledger://receipts/other"},
               "r"
             )

    stale = land_view(%{"current" => false, "settled" => true})

    assert {:refusal, "stale_field"} =
             Store.collapse_at_land(
               store,
               stale,
               land_field(),
               %{"seq" => 2, "evidence_ref" => "ledger://receipts/land-1"},
               "r"
             )

    unsettled = land_view(%{"current" => true, "settled" => false})

    assert {:refusal, "not_settled"} =
             Store.collapse_at_land(
               store,
               unsettled,
               land_field(),
               %{"seq" => 2, "evidence_ref" => "ledger://receipts/land-1"},
               "r"
             )
  end

  test "propagate_change marks non-landed dependents only (I6, §7)" do
    store = recorded_store()

    change = %{
      "provenance_ref" => artefact_ref(),
      "change_kind" => "repropose",
      "detected_at_cut" => [["g/n", 3]]
    }

    assert {:ok, store, [mark]} = Store.propagate_change(store, change, [])

    # Repeating the same change writes no second mark: marks are
    # idempotent on (node, changed ref, change kind, cut).
    assert {:ok, store, []} = Store.propagate_change(store, change, [])
    assert length(Store.marks(store)) == 1
    assert mark["node_id"] == "g/n"
    assert mark["change_kind"] == "repropose"
    assert Store.marks(store) == [mark]

    assert {:ok, _store, []} = Store.propagate_change(store, change, ["g/n"])
    assert {:ok, _store, []} = Store.propagate_change(store, change, MapSet.new(["g/n"]))

    assert Store.dependents(store, artefact_ref()) == ["g/n"]
    assert Store.dependents(store, artefact_ref("other/id")) == []

    assert {:error, :invalid_input} =
             Store.propagate_change(
               store,
               %{"provenance_ref" => artefact_ref(), "change_kind" => "bogus"},
               []
             )
  end

  test "settled? requires reconciled and three agreeing counts per cut node (§8)" do
    counts = %{"g/n" => %{"history" => 1, "ledger" => 1, "flow" => 1}}
    assert Store.settled?(field(), counts)
    refute Store.settled?(field(), %{"g/n" => %{"history" => 2, "ledger" => 1, "flow" => 1}})
    refute Store.settled?(field(), %{})
    refute Store.settled?(field(%{"reconciliation" => "unreconciled"}), counts)
  end

  test "decay verdicts: current, stale by age, stale by reconciliation, decayed by mandatory loss (§9.1)" do
    base = %{
      "current_seqs" => %{"g/n" => 1},
      "superseded_components" => [],
      "mandatory_ids" => ["ledger/g/n/history"],
      "unresolved_mandatory" => [],
      "reconciliation_now" => "reconciled",
      "admissible_now" => true
    }

    report = Store.decay_report(field(), [["g/n", 1]], base)
    assert report["verdict"] == "current"
    assert report["age_transitions"] == 0

    aged = Store.decay_report(field(), [["g/n", 4]], %{base | "current_seqs" => %{"g/n" => 4}})
    assert aged["verdict"] == "stale"
    assert aged["age_transitions"] == 3

    unreconciled =
      Store.decay_report(field(), [["g/n", 1]], %{base | "reconciliation_now" => "unreconciled"})

    assert unreconciled["verdict"] == "stale"
    assert unreconciled["unreconciled_inputs"]

    decayed =
      Store.decay_report(field(), [["g/n", 1]], %{
        base
        | "superseded_components" => ["ledger/g/n/history"]
      })

    assert decayed["verdict"] == "decayed"

    decayed2 =
      Store.decay_report(field(), [["g/n", 1]], %{base | "unresolved_mandatory" => ["ledger/x"]})

    assert decayed2["verdict"] == "decayed"

    # A view omitting admissible_now has not shown admissibility:
    # the report fails closed, never "current" on an omitted fact.
    omitted = Store.decay_report(field(), [["g/n", 1]], Map.delete(base, "admissible_now"))
    assert omitted["verdict"] == "decayed"
  end
end
