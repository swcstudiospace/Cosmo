defmodule OmegaHost.Cognitiveos.StoreTablesTest do
  @moduledoc """
  The store/tables seam (mirroring the Spacetime twin's
  store_tables_test): the four §8.1 tables exist as Databend DDL in
  the host style, the pure row builders produce the canonical shapes
  the inserts write, and the in-memory store enforces insert-only +
  idempotence. The live plane is disabled in the estate test env, so
  the Ledger-backed inserts are exercised only through their row
  builders — the same limitation the Spacetime twin records; no
  live-plane proof is claimed.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Cognitiveos.{Canonical, Store, Tables}

  test "the four tables are declared, additive and insert-only in shape" do
    assert Tables.tables() == [
             "continuum_cognitiveos_superpositions",
             "continuum_cognitiveos_snapshots",
             "continuum_cognitiveos_emergences",
             "continuum_cognitiveos_reports"
           ]

    assert length(Tables.ddl()) == 4

    for stmt <- Tables.ddl() do
      assert stmt =~ "CREATE TABLE IF NOT EXISTS continuum_cognitiveos_"
    end
  end

  test "row builders carry the canonical serialisations of §8.2" do
    specs = [
      %{
        "slug" => "gate-review",
        "candidate_state" => "gated",
        "label" => "Gate review path",
        "seed_weight" => 5
      },
      %{
        "slug" => "land-direct",
        "candidate_state" => "landed",
        "label" => "Direct landing path",
        "seed_weight" => 5
      }
    ]

    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, "g/n", "g", [["g/n", 1]], 1, specs)

    row = Tables.superposition_row(sup, "2026-12-24T00:00:00Z")
    assert row["superposition_id"] == "g/n#s1"
    assert row["generation"] == 1
    assert row["supersedes"] == nil
    assert row["opened_at_cut_json"] == ~S([["g/n",1]])
    assert row["branches_json"] =~ ~S("seed_weight":5)

    {:ok, snap} = Store.fetch_snapshot(store, "g/n#s1", 0)
    srow = Tables.snapshot_row(snap)
    assert srow["batch_json"] == "[]"
    assert srow["weights_json"] == Canonical.encode(snap["weights"])
    assert snap["weights"] |> Enum.map(& &1["weight"]) |> Enum.sum() == 1_000_000_000
  end

  test "emergence row builder carries the citation fields (nullable spacetime seam)" do
    specs = [
      %{
        "slug" => "gate-review",
        "candidate_state" => "gated",
        "label" => "Gate review path",
        "seed_weight" => 5
      },
      %{
        "slug" => "land-direct",
        "candidate_state" => "landed",
        "label" => "Direct landing path",
        "seed_weight" => 5
      }
    ]

    {:ok, store, sup} =
      Store.open_superposition(Store.new(), %{}, "g/n", "g", [["g/n", 1]], 1, specs)

    view = %{
      transitions: %{
        {"g/n", 4} => %{"event" => "GATE", "question" => "Q?", "evidence_ref" => nil}
      }
    }

    {:ok, _store, record} =
      Store.emerge_at_gate(store, view, sup["superposition_id"], %{"seq" => 4}, nil, nil, "rcpt")

    row = Tables.emergence_row(record)
    assert row["emergence_id"] == "g/n@4:emerge:gate"
    assert row["spacetime_collapse_id"] == nil
    assert row["question"] == "Q?"
    assert row["evidence_ref"] == nil
    assert {:ok, _} = Jason.decode(row["weights_json"])
  end

  test "store idempotence: seeding the same receipt twice keeps the first row (§5.1 model)" do
    store = Store.new()
    store = Store.seed_receipt(store, "r1", "cognitiveos.emergence", "gate", "first")
    store = Store.seed_receipt(store, "r1", "cognitiveos.emergence", "gate", "second")
    {:ok, receipt} = Store.fetch_receipt(store, "r1")
    assert receipt["detail"] == "first"
  end
end
