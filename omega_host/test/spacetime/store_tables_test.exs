defmodule OmegaHost.Spacetime.StoreTablesTest do
  @moduledoc """
  The artefact store's insert-only discipline (I8, §6.1, §11) and
  the Databend DDL for the three Spacetime tables: additive only,
  `CREATE TABLE IF NOT EXISTS`, in the host's Learning Store style.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Spacetime.{Canonical, Kernel, Store, Tables}

  defp ref(kind, id), do: %{"kind" => kind, "id" => id, "hash" => Canonical.hash_raw(id)}

  defp field(node \\ "g/n") do
    cands =
      [
        %{
          "component_id" => "ledger/#{node}/history",
          "kind" => "ledger",
          "key" => node,
          "value_ref" => ref("ledger_row", "continuum_transitions/#{node}@1"),
          "provenance" => ref("ledger_row", "continuum_transitions/#{node}@1"),
          "source_seq" => 1,
          "token_estimate" => 10,
          "mandatory" => true,
          "provenance_resolves" => true,
          "superseded_at_cut" => false
        },
        %{
          "component_id" => "constraint/task",
          "kind" => "constraint",
          "key" => "task",
          "value_ref" => ref("artefact", "task:#{node}"),
          "provenance" => ref("artefact", "task:#{node}"),
          "source_seq" => 0,
          "token_estimate" => 10,
          "mandatory" => true,
          "provenance_resolves" => true,
          "superseded_at_cut" => false
        }
      ]

    {:ok, field} =
      Kernel.assemble(node, [[node, 1]], %{
        "assembly_version" => "1.0.0",
        "component_priorities" => %{
          "constraint" => 60,
          "evidence" => 40,
          "flow" => 30,
          "ledger" => 50,
          "skill" => 20
        },
        "token_budget" => 4096
      }, %{"candidates" => cands, "reconciliation" => "reconciled", "reconciliation_detail" => %{"history" => 1, "ledger" => 1, "flow" => 1}})

    field
  end

  test "RecordAssembly is idempotent and never overwrites (§6.1, I8)" do
    f = field()
    store = Store.new()
    assert {:inserted, store} = Store.record_assembly(store, f)
    assert {:already_recorded, store} = Store.record_assembly(store, f)
    assert {:ok, ^f} = Store.fetch_assembly(store, f["assembly_id"])
    assert length(Store.assemblies(store)) == 1
  end

  test "marks are insert-only and duplicate-refusing (§7.3)" do
    mark = %{
      "node_id" => "g/n",
      "changed_provenance_ref" => ref("receipt", "rcpt-1"),
      "change_kind" => "receipt_superseded",
      "detected_at_cut" => [["g/n", 1]]
    }

    store = Store.new()
    assert {:inserted, store} = Store.record_mark(store, mark)
    assert {:already_recorded, store} = Store.record_mark(store, mark)
    assert Store.marks(store) == [mark]
  end

  test "the store and tables expose no update or delete surface (I8)" do
    for mod <- [Store, Tables] do
      names = Enum.map(mod.__info__(:functions), fn {name, _arity} -> Atom.to_string(name) end)
      refute Enum.any?(names, &String.starts_with?(&1, "update"))
      refute Enum.any?(names, &String.starts_with?(&1, "delete"))
    end
  end

  test "DDL: exactly the three §11 tables, CREATE TABLE IF NOT EXISTS, no ALTER/DROP" do
    ddl = Tables.ddl()
    assert length(ddl) == 3
    assert Tables.tables() == [
             "continuum_spacetime_assemblies",
             "continuum_spacetime_collapses",
             "continuum_spacetime_marks"
           ]

    joined = Enum.join(ddl, "\n")
    assert length(String.split(joined, "CREATE TABLE IF NOT EXISTS")) - 1 == 3
    refute joined =~ "ALTER"
    refute joined =~ "DROP"
    for table <- Tables.tables(), do: assert(joined =~ table)
  end

  test "row builders carry the storage.sql column shapes" do
    f = field()
    row = Tables.assembly_row(f, "2026-12-24T00:00:00.000Z")
    assert row["assembly_id"] == f["assembly_id"]
    assert row["cut_json"] == Canonical.encode([["g/n", 1]])
    assert row["cut_hash"] == f["cut_hash"]
    assert row["field_json"] == Kernel.canonical_field(f)
    assert row["reconciliation"] == "reconciled"

    mark = %{
      "node_id" => "g/n",
      "changed_provenance_ref" => ref("receipt", "rcpt-1"),
      "change_kind" => "repropose",
      "detected_at_cut" => [["g/n", 2]]
    }

    mrow = Tables.mark_row(mark)
    assert mrow["change_kind"] == "repropose"
    assert mrow["detected_at_cut_json"] == ~S([["g/n",2]])
    assert mrow["changed_provenance_ref"] == Canonical.encode(mark["changed_provenance_ref"])
  end

  test "collapse ids are deterministic (§2.3) and receipt refs are the only LAND form (§2)" do
    assert Store.collapse_id("g/n", 4, "land") == "g/n@4:land"
    assert Store.collapse_id("g/n", 2, "gate") == "g/n@2:gate"
    assert Store.receipt_ref?("ledger://receipts/rcpt-1")
    refute Store.receipt_ref?("ledger://receipts/")
    refute Store.receipt_ref?("sha256:abc")
    refute Store.receipt_ref?(nil)
  end
end
