defmodule CosmoHost.Agent.ShownTest do
  @moduledoc "Which lines count as shown, from the journal, and across a restart."

  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Shown, Tools}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  @hash String.duplicate("a", 64)

  defp read_row(seq, lines) do
    content = "path: f\nsha256: #{@hash}\n#{lines}\n1|x\n"

    %{
      "kind" => "tool_result",
      "name" => "workspace_read",
      "status" => "ok",
      "seq" => seq,
      "content" => content
    }
  end

  defp reply(seq), do: %{"kind" => "assistant", "seq" => seq}

  # Records are newest first, as the session keeps them.
  test "only what was read before the last reply, and after the summary, is shown" do
    records = [
      read_row(7, "lines 9-9 of 9"),
      reply(6),
      read_row(5, "lines 4-5 of 9"),
      read_row(4, "lines 3-3 of 9"),
      %{"kind" => "summary", "seq" => 3, "through" => 2},
      read_row(2, "lines 1-1 of 9"),
      reply(1)
    ]

    assert Shown.versions(records) == %{{"f", @hash} => [{2, 5}]}
  end

  test "a read that showed no line still names the version" do
    records = [reply(2), read_row(1, "no whole line of 3 shown")]
    assert Shown.versions(records) == %{{"f", @hash} => []}
  end

  describe "a session" do
    setup do
      root = Path.join(System.tmp_dir!(), "cosmo-shown-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      File.write!(Path.join(root, "a.txt"), "one\ntwo\n")
      previous = Application.fetch_env(:cosmo_host, :agent_workspace)
      Application.put_env(:cosmo_host, :agent_workspace, root)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:cosmo_host, :agent_workspace, old)
          :error -> Application.delete_env(:cosmo_host, :agent_workspace)
        end

        File.rm_rf!(root)
      end)

      %{root: root, hash: :crypto.hash(:sha256, "one\ntwo\n") |> Base.encode16(case: :lower)}
    end

    for restart? <- [false, true] do
      test "accepts and refuses the same edits, restarted: #{restart?}", context do
        opts = [
          provider: Scripted,
          tools: Tools.Workspace.tools(),
          journal: Journal.Memory,
          graph: Graph.Memory
        ]

        edit = fn line ->
          use_tool("workspace_edit", %{
            "path" => "a.txt",
            "hash" => context.hash,
            "edits" => [[line, line, "new"]]
          })
        end

        start_supervised!(
          {Scripted,
           [
             use_tool("workspace_read", %{"path" => "a.txt", "limit" => 1}),
             done(),
             edit.(2),
             done(),
             edit.(1),
             done()
           ]}
        )

        {:ok, id} = Agent.open_session(opts)
        :ok = Agent.subscribe(id)
        {:ok, _} = Agent.submit(id, "read")
        turn_end(id)

        if unquote(restart?) do
          :ok = GenServer.stop(Agent.whereis(id))
          {:ok, _} = Agent.revive(id, opts)
        end

        unseen = approved_edit(id)
        assert unseen["status"] == "failed"
        assert unseen["content"] =~ "unseen_lines"

        assert approved_edit(id)["status"] == "ok"
        assert File.read!(Path.join(context.root, "a.txt")) == "new\ntwo\n"
      end
    end
  end

  defp approved_edit(id) do
    {:ok, _} = Agent.submit(id, "edit")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested", "id" => call}}, 5_000
    :ok = Agent.answer_approval(id, call, true, principal: "operator")
    turn_end(id)
    {:ok, transcript} = Agent.transcript(id)
    transcript |> Enum.filter(&(&1["kind"] == "tool_result")) |> List.last()
  end

  defp turn_end(id),
    do: assert_receive({:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000)

  defp done, do: {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}

  defp use_tool(name, args) do
    call = %{id: "c1", name: name, args: args}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end
end
