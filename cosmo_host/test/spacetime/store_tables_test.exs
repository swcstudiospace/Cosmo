defmodule CosmoHost.Spacetime.TablesTest do
  @moduledoc """
  The tables seam: the three §11 tables exist as Databend DDL in
  the host style, the pure row builders produce the canonical
  shapes the inserts write, and the duplicate decision is pinned.
  The live plane is disabled in the estate test env, so the
  Ledger-backed inserts are exercised only through their row
  builders — the same limitation the CognitiveOS twin's
  store_tables_test records; no live-plane proof is claimed.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Spacetime.Tables

  test "the DDL is exactly the three §11 tables, additive and insert-only in shape" do
    assert Tables.tables() == [
             "continuum_spacetime_assemblies",
             "continuum_spacetime_collapses",
             "continuum_spacetime_marks"
           ]

    assert length(Tables.ddl()) == 3

    for {statement, table} <- Enum.zip(Tables.ddl(), Tables.tables()) do
      assert statement =~ "CREATE TABLE IF NOT EXISTS #{table}"
    end

    joined = Enum.join(Tables.ddl(), "\n")
    assert joined =~ "assembly_id"
    assert joined =~ "collapse_id"
    assert joined =~ "changed_provenance_ref"
    # Insert-only (I8): the DDL surface carries no update/delete.
    refute joined =~ "UPDATE"
    refute joined =~ "DELETE"
  end

  defp field do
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
      "components" => [],
      "decision_trace" => [],
      "status" => "provisional"
    }
  end

  test "assembly_row carries the canonical field without its derived status" do
    row = Tables.assembly_row(field())
    assert row["assembly_id"] == field()["assembly_id"]
    assert row["cut_json"] == ~s|[["g/n",1]]|
    assert {:ok, stored} = Jason.decode(row["field_json"])
    assert stored["assembly_id"] == field()["assembly_id"]
    # Status is a derived view (§2.2), never stored mutable state.
    refute Map.has_key?(stored, "status")
  end

  test "collapse_row and mark_row carry exactly the §11 columns" do
    record = %{
      "collapse_id" => "g/n@1:gate",
      "node_id" => "g/n",
      "graph_id" => "g",
      "kind" => "gate",
      "assembly_id" => "sha256:x",
      "transition_seq" => 1,
      "question" => "Ship it?",
      "evidence_ref" => nil,
      "collapse_receipt_id" => "stc-r"
    }

    row = Tables.collapse_row(record)

    assert Map.keys(row) |> Enum.sort() == [
             "assembly_id",
             "collapse_id",
             "collapse_receipt_id",
             "evidence_ref",
             "graph_id",
             "kind",
             "node_id",
             "question",
             "transition_seq"
           ]

    mark = %{
      "node_id" => "g/n",
      "changed_provenance_ref" => %{"kind" => "ledger", "id" => "x", "hash" => "sha256:y"},
      "change_kind" => "repropose",
      "detected_at_cut" => [["g/n", 3]]
    }

    mark_row = Tables.mark_row(mark)
    assert mark_row["node_id"] == "g/n"
    assert mark_row["detected_at_cut_json"] == ~s|[["g/n",3]]|
    assert {:ok, decoded} = Jason.decode(mark_row["changed_provenance_ref"])
    assert decoded["id"] == "x"
  end

  test "the duplicate decision over the collapse-id query" do
    assert :ok = Tables.collapse_absent({:ok, []})
    assert {:error, "duplicate_collapse"} = Tables.collapse_absent({:ok, [["g/n@1:gate"]]})
    assert {:error, :boom} = Tables.collapse_absent({:error, :boom})
  end
end
