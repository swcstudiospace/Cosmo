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
end
