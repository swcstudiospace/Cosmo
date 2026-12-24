defmodule CosmoHost.Agent.Tools.SessionSearchTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Tools.SessionSearch

  setup do
    previous = Application.fetch_env(:cosmo_host, :agent_journal)
    Application.put_env(:cosmo_host, :agent_journal, Journal.Memory)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_journal, old)
        :error -> Application.delete_env(:cosmo_host, :agent_journal)
      end
    end)

    n = System.unique_integer([:positive])
    [first, second] = ["agt-s1-#{n}", "agt-s2-#{n}"]
    # These are not real sessions: keep them out of `Agent.list/0` afterwards.
    on_exit(fn -> Agent.update(Journal.Memory, &Map.drop(&1, [first, second])) end)

    [tool] = SessionSearch.tools()
    %{tool: tool, mark: "zebra#{n}q", first: first, second: second}
  end

  test "finds text across sessions, newest first, within the limit", %{
    tool: tool,
    mark: mark,
    first: first,
    second: second
  } do
    :ok =
      Journal.Memory.append(first, [
        entry(1, "input", "content", "older #{String.upcase(mark)}"),
        entry(2, "tool_result", "content", "not searched #{mark}")
      ])

    :ok =
      Journal.Memory.append(second, [
        entry(3, "assistant", "text", String.duplicate("x", 1_000) <> " #{mark} tail"),
        entry(4, "summary", "text", "summary of #{mark}")
      ])

    assert [summary, assistant, input] = search(tool, %{"query" => mark})
    assert %{"session_id" => ^second, "kind" => "summary", "turn" => 4} = summary
    assert %{"session_id" => ^second, "kind" => "assistant"} = assistant
    assert %{"session_id" => ^first, "kind" => "input"} = input
    assert assistant["snippet"] =~ "#{mark} tail"
    assert String.length(assistant["snippet"]) < 300

    assert [^summary] = search(tool, %{"query" => mark, "limit" => 1})
  end

  test "skips the caller's own current turn", %{tool: tool, mark: mark, first: first} do
    :ok =
      Journal.Memory.append(first, [
        entry(1, "input", "content", "earlier #{mark}"),
        entry(2, "input", "content", "current #{mark}")
      ])

    assert [%{"turn" => 1}] = search(tool, %{"query" => mark}, %{session_id: first, turn: 2})
  end

  test "treats SQL metacharacters as plain text", %{tool: tool, mark: mark, first: first} do
    hostile = "#{mark}' OR '1'='1 %_\\"

    :ok =
      Journal.Memory.append(first, [
        entry(1, "input", "content", "literal #{hostile} here"),
        entry(2, "input", "content", "#{mark} unrelated")
      ])

    assert [%{"turn" => 1}] = search(tool, %{"query" => hostile})
    assert [] = search(tool, %{"query" => "#{mark}%"})
  end

  test "the ledger statement keeps a quote inside its literal", %{mark: mark} do
    sql = Journal.Ledger.search_sql("#{mark}'; DROP TABLE x; --", 5)

    assert sql =~ "#{mark}\\'; drop table x; --') > 0"
  end

  defp entry(n, kind, field, text) do
    %{
      "seq" => n,
      "turn" => n,
      "kind" => kind,
      "at" => "2026-01-01T00:00:0#{n}Z",
      field => text
    }
  end

  defp search(tool, args, context \\ %{session_id: "agt-caller", turn: 1}) do
    assert {:ok, json} = tool.run.(args, context)
    Jason.decode!(json)
  end
end
