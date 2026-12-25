defmodule CosmoHost.Agent.Journal.LedgerTest do
  @moduledoc "The ledger journal reads past short result pages without losing rows."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Journal
  alias CosmoHost.TestDatabend

  @moduletag :tmp_dir

  defp row(seq) do
    detail = Jason.encode!(%{"seq" => seq, "kind" => "note"})
    [id(seq), "ts", "agent/agt-a", "omega-host", "agent.journal", "OK", detail]
  end

  defp id(seq), do: "rcpt-agent-agt-a-" <> String.pad_leading(Integer.to_string(seq), 10, "0")

  test "load returns every record, a short page included, in order", %{tmp_dir: tmp} do
    TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "receipt_id > ''" -> [row(1), row(2)]
        sql =~ "receipt_id > '#{id(2)}'" -> [row(3)]
        sql =~ "receipt_id > '#{id(3)}'" -> []
      end
    end)

    assert {:ok, records} = Journal.Ledger.load("agt-a")
    assert Enum.map(records, & &1["seq"]) == [1, 2, 3]
  end
end
