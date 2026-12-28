defmodule CosmoHost.Continuum.LedgerQueryTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.TestDatabend

  @moduletag :tmp_dir

  test "every result page is followed, an empty running one included", %{tmp_dir: tmp} do
    page = fn state, rows, next ->
      {:response, %{"state" => state, "data" => rows, "next_uri" => next}}
    end

    TestDatabend.start!(tmp, fn
      {:page, "/v1/query/q/page/0"} -> page.("Succeeded", [[1]], "/v1/query/q/page/1")
      {:page, "/v1/query/q/page/1"} -> page.("Succeeded", [[2]], nil)
      _sql -> page.("Running", [], "/v1/query/q/page/0")
    end)

    assert {:ok, [[1], [2]]} = Ledger.query("SELECT n")
  end

  test "a next_uri off the query API is not followed", %{tmp_dir: tmp} do
    TestDatabend.start!(tmp, fn _sql ->
      {:response, %{"state" => "Running", "data" => [], "next_uri" => "@ledger.invalid/x"}}
    end)

    assert {:error, {:unexpected_response, _}} = Ledger.query("SELECT n")
  end

  test "receipts_for_tool refuses a non-positive limit" do
    assert {:error, :invalid_input} = Ledger.receipts_for_tool("g", "t", 0)
  end

  test "a transition insert is idempotent on (node_id, seq)", %{tmp_dir: tmp} do
    test = self()

    TestDatabend.start!(tmp, fn
      "SELECT from_state" <> _ ->
        [["proposed", "active", "ACTIVATE", nil, ""]]

      sql ->
        send(test, {:sql, sql})
        []
    end)

    record = %{"from" => "proposed", "to" => "active", "event" => "ACTIVATE", "at" => "t"}
    assert :ok = Ledger.insert_transition("g/n", "g", 1, record, "")

    other = %{record | "to" => "held", "event" => "HOLD"}
    assert {:error, {:seq_conflict, 1}} = Ledger.insert_transition("g/n", "g", 1, other, "")

    refute_received {:sql, _}
  end

  test "retire_graph journals one append-only row", %{tmp_dir: tmp} do
    test = self()

    TestDatabend.start!(tmp, fn
      "CREATE TABLE" <> _ ->
        []

      "SELECT graph_id, retired_at" <> _ ->
        []

      "REPLACE INTO continuum_graph_retirements" <> sql ->
        send(test, {:sql, sql})
        []

      sql ->
        send(test, {:unexpected_sql, sql})
        []
    end)

    assert {:ok, row} = Ledger.retire_graph("legacy-graph", "Owner ruling 2026-12-28", "a note")
    assert row["graph_id"] == "legacy-graph"
    assert row["authority"] == "Owner ruling 2026-12-28"
    assert row["note"] == "a note"
    assert_received {:sql, insert}
    assert insert =~ "'legacy-graph'"
    assert insert =~ "'Owner ruling 2026-12-28'"
    refute_received {:unexpected_sql, _}
  end

  test "retire_graph on an already-retired graph writes nothing", %{tmp_dir: tmp} do
    test = self()
    existing = [["legacy-graph", "2026-12-28T00:00:00.000Z", "Owner ruling", ""]]

    TestDatabend.start!(tmp, fn
      "CREATE TABLE" <> _ ->
        []

      "SELECT graph_id, retired_at" <> _ ->
        existing

      sql ->
        send(test, {:sql, sql})
        []
    end)

    assert {:ok, row} = Ledger.retire_graph("legacy-graph", "Owner ruling")
    assert row["retired_at"] == "2026-12-28T00:00:00.000Z"
    refute_received {:sql, _}
  end

  test "retire_graph refuses an invalid graph id and an empty authority" do
    assert {:error, :invalid_input} = Ledger.retire_graph("has/slash", "ruling")
    assert {:error, :invalid_input} = Ledger.retire_graph("fine", "")
  end

  test "a missing retirement journal reads as no retirements", %{tmp_dir: tmp} do
    TestDatabend.start!(tmp, fn _sql ->
      {:error, "Table 'kanbanos_bridge.continuum_graph_retirements' does not exist"}
    end)

    assert {:ok, []} = Ledger.graph_retirements()
    assert {:ok, []} = Ledger.retired_graph_ids()
  end

  test "retire_graph refuses a whitespace-only authority and a non-binary note" do
    assert {:error, :invalid_input} = Ledger.retire_graph("fine", "   ")
    assert {:error, :invalid_input} = Ledger.retire_graph("fine", "ruling", 42)
  end

  test "duplicate journal rows for one graph read as a single disposition", %{tmp_dir: tmp} do
    rows = [
      ["legacy-graph", "2026-12-28T00:00:00.000Z", "Owner ruling", ""],
      ["legacy-graph", "2026-12-28T00:05:00.000Z", "Owner ruling", ""]
    ]

    TestDatabend.start!(tmp, fn
      "SELECT graph_id, retired_at" <> _ -> rows
      _sql -> []
    end)

    assert {:ok, [row]} = Ledger.graph_retirements()
    assert row["retired_at"] == "2026-12-28T00:00:00.000Z"
    assert {:ok, ["legacy-graph"]} = Ledger.retired_graph_ids()
  end

  test "a missing database error is not read as an empty journal", %{tmp_dir: tmp} do
    TestDatabend.start!(tmp, fn _sql ->
      {:error, "Database 'kanbanos_bridge' does not exist"}
    end)

    assert {:error, _} = Ledger.graph_retirements()
  end
end
