defmodule CosmoHost.Agent.SubagentCoordinationTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{ChildPool, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools.Delegate

  @moduletag :capture_log

  # Answers from the test once it is told the session and request ref.
  defmodule Held do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(%{session_id: session_id}, reply_to, ref) do
      send(
        Application.fetch_env!(:cosmo_host, :subcoord_test_pid),
        {:held, session_id, reply_to, ref}
      )

      :ok
    end
  end

  setup do
    [delegate] = Delegate.tools()
    plain = for name <- ["echo", "deploy"], do: %{delegate | name: name}

    put_env(:agent_tools, plain ++ [delegate])
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    put_env(:subcoord_test_pid, self())
    put_env(:agent_keep_alive_children, false)

    %{delegate: delegate}
  end

  # ------------------------------------------------------------------
  # Structured results

  test "a result schema gives the child a terminal yield tool and returns validated JSON",
       %{delegate: delegate} do
    scripted([yield_call("c1", %{"answer" => "42"})])
    context = context(tools: ["echo", "delegate"])

    schema = %{
      "type" => "object",
      "properties" => %{"answer" => %{"type" => "string"}},
      "required" => ["answer"]
    }

    assert {:ok, json} = delegate.run.(%{"task" => "compute", "result" => schema}, context)
    assert Jason.decode!(json) == %{"answer" => "42"}

    assert [request] = Scripted.requests()
    yield = Enum.find(request.tools, &(&1.name == "yield"))
    assert yield.ends_turn == true
    assert yield.required == ["answer"]
    assert yield.schema["properties"]["answer"]["type"] == "string"
    assert length(Scripted.requests()) == 1

    child = request.session_id

    assert {:ok, entries} = Agent.child_registry(context.session_id)

    assert Enum.any?(entries, fn entry ->
             entry["child_id"] == child and entry["status"] == "completed" and
               entry["pooled"] == false and entry["parent_id"] == context.session_id
           end)

    assert {:ok, %{"child_id" => ^child, "status" => "completed"}} =
             Agent.child_status(context.session_id, child)

    assert {:ok, %{"child_id" => ^child}} = Agent.child_status(child)
  end

  test "an invalid structured result is a tool error and the child can retry",
       %{delegate: delegate} do
    scripted([
      yield_call("c1", %{"user" => %{"name" => 7}}),
      yield_call("c2", %{"user" => %{"name" => "Ada"}, "tags" => ["a", "b"], "extra" => true})
    ])

    schema = %{
      "type" => "object",
      "properties" => %{
        "user" => %{
          "type" => "object",
          "properties" => %{"name" => %{"type" => "string"}},
          "required" => ["name"]
        },
        "tags" => %{"type" => "array", "items" => %{"type" => "string"}}
      },
      "required" => ["user"]
    }

    context = context(tools: ["echo", "delegate"])

    assert {:ok, json} =
             delegate.run.(%{"task" => "compute", "result" => schema}, context)

    assert Jason.decode!(json) == %{
             "user" => %{"name" => "Ada"},
             "tags" => ["a", "b"],
             "extra" => true
           }

    assert length(Scripted.requests()) == 2

    [first, _second] = Scripted.requests()
    child = first.session_id
    assert {:ok, transcript} = Agent.transcript(child)

    assert Enum.any?(transcript, fn
             %{
               "kind" => "tool_result",
               "name" => "yield",
               "status" => "failed",
               "content" => content
             } ->
               content =~ "invalid structured result"

             _entry ->
               false
           end)
  end

  test "a child that finishes without yielding is a settlement error", %{delegate: delegate} do
    scripted([reply("plain answer")])

    schema = %{
      "type" => "object",
      "properties" => %{"answer" => %{"type" => "string"}},
      "required" => ["answer"]
    }

    assert {:error, message} =
             delegate.run.(%{"task" => "compute", "result" => schema}, context())

    assert message =~ "structured"
    assert length(Scripted.requests()) == 1
  end

  test "an invalid result schema is refused before a child opens", %{delegate: delegate} do
    scripted([])

    assert {:error, message} =
             delegate.run.(%{"task" => "compute", "result" => %{"type" => "array"}}, context())

    assert message =~ "result schema"
    assert Scripted.requests() == []
  end

  # ------------------------------------------------------------------
  # Keep-alive child pool

  test "a keep-alive child is reused by session id and pid", %{delegate: delegate} do
    scripted([reply("one"), reply("two")])
    parent = unique("pool-parent")
    on_exit(fn -> ChildPool.cleanup(parent) end)

    context =
      context(
        session_id: parent,
        tools: ["echo", "delegate"],
        keep_alive_children: true,
        child_pool_size: 2,
        child_pool_ttl_ms: 5_000
      )

    assert {:ok, "one"} = delegate.run.(%{"task" => "one", "role" => "worker"}, context)
    [first] = Scripted.requests()
    child = first.session_id
    pid = Agent.whereis(child)
    assert is_pid(pid)

    assert {:ok, entries} = Agent.child_registry(parent)

    assert Enum.any?(entries, fn entry ->
             entry["child_id"] == child and entry["role"] == "worker" and
               entry["status"] == "pooled" and entry["pooled"] == true
           end)

    assert {:ok, "two"} = delegate.run.(%{"task" => "two", "role" => "worker"}, context)
    requests = Scripted.requests()
    assert length(requests) == 2
    assert Enum.all?(requests, &(&1.session_id == child))
    assert Agent.whereis(child) == pid
  end

  test "a busy child is not handed out and key mismatch opens a new child",
       %{delegate: delegate} do
    put_env(:agent_provider, Held)
    parent = unique("busy-parent")
    on_exit(fn -> ChildPool.cleanup(parent) end)

    context =
      context(
        session_id: parent,
        tools: ["echo", "delegate"],
        keep_alive_children: true,
        child_pool_size: 2,
        child_pool_ttl_ms: 5_000
      )

    first_task = Task.async(fn -> delegate.run.(%{"task" => "long", "role" => "w"}, context) end)
    assert_receive {:held, child1, reply_to1, ref1}, 3_000

    second_task =
      Task.async(fn -> delegate.run.(%{"task" => "long2", "role" => "w"}, context) end)

    assert_receive {:held, child2, reply_to2, ref2}, 3_000

    assert child1 != child2

    send(reply_to1, {:agent_model, ref1, reply("first")})
    send(reply_to2, {:agent_model, ref2, reply("second")})

    assert {:ok, "first"} = Task.await(first_task, 5_000)
    assert {:ok, "second"} = Task.await(second_task, 5_000)
    assert length(ChildPool.idle_children(parent)) == 2

    # A different role has a different pool key and opens a new child.
    scripted([reply("third")])
    assert {:ok, "third"} = delegate.run.(%{"task" => "third", "role" => "other"}, context)
    [third] = Scripted.requests()
    assert third.session_id not in [child1, child2]
  end

  test "a pooled child expires after its TTL and is not reused", %{delegate: delegate} do
    scripted([reply("one"), reply("two")])
    parent = unique("ttl-parent")
    on_exit(fn -> ChildPool.cleanup(parent) end)

    context =
      context(
        session_id: parent,
        tools: ["echo", "delegate"],
        keep_alive_children: true,
        child_pool_size: 2,
        child_pool_ttl_ms: 30
      )

    assert {:ok, "one"} = delegate.run.(%{"task" => "one", "role" => "w"}, context)
    [first] = Scripted.requests()
    child = first.session_id
    assert Agent.whereis(child) != nil

    eventually(fn ->
      ChildPool.idle_children(parent) == [] and Agent.whereis(child) == nil
    end)

    assert {:ok, "two"} = delegate.run.(%{"task" => "two", "role" => "w"}, context)
    requests = Scripted.requests()
    assert length(requests) == 2
    assert Enum.at(requests, 1).session_id != child
  end

  test "an errored child is not reused", %{delegate: delegate} do
    scripted([{:error, :boom}, reply("ok")])
    parent = unique("error-parent")
    on_exit(fn -> ChildPool.cleanup(parent) end)

    context =
      context(
        session_id: parent,
        tools: ["echo", "delegate"],
        keep_alive_children: true,
        child_pool_size: 2,
        child_pool_ttl_ms: 5_000
      )

    assert {:error, message} = delegate.run.(%{"task" => "bad", "role" => "w"}, context)
    assert message =~ "provider_failed"
    [first] = Scripted.requests()

    assert {:ok, "ok"} = delegate.run.(%{"task" => "good", "role" => "w"}, context)
    requests = Scripted.requests()
    assert length(requests) == 2
    assert Enum.at(requests, 1).session_id != first.session_id
  end

  test "pooled children are cleaned up when their parent process dies",
       %{delegate: delegate} do
    scripted([reply("one")])
    parent = unique("death-parent")
    test = self()

    parent_pid =
      spawn(fn ->
        Registry.register(CosmoHost.Agent.Registry, parent, nil)
        send(test, :parent_registered)

        receive do
          :stop -> :ok
        end
      end)

    assert_receive :parent_registered, 2_000

    context =
      context(
        session_id: parent,
        tools: ["echo", "delegate"],
        keep_alive_children: true,
        child_pool_size: 2,
        child_pool_ttl_ms: 5_000
      )

    assert {:ok, "one"} = delegate.run.(%{"task" => "one", "role" => "w"}, context)
    [first] = Scripted.requests()
    child = first.session_id
    assert Agent.whereis(child) != nil

    monitor = Process.monitor(parent_pid)
    send(parent_pid, :stop)
    assert_receive {:DOWN, ^monitor, :process, _, _}, 2_000

    eventually(fn ->
      Agent.whereis(child) == nil and ChildPool.idle_children(parent) == []
    end)
  end

  # ------------------------------------------------------------------
  # Family messaging and claim board

  test "family messages are scoped to parent and siblings, with durable read receipts" do
    parent = register_session(unique("parent"))
    sibling_a = register_session(unique("a"), parent, 1)
    sibling_b = register_session(unique("b"), parent, 1)
    unrelated = register_session(unique("u"))

    assert {:ok, message} = Agent.family_send(sibling_a, "hello family")
    assert message["sender"] == sibling_a
    assert message["parent_id"] == parent
    assert message["depth"] == 1

    assert {:ok, inbox_b} = Agent.family_inbox(sibling_b)
    assert Enum.any?(inbox_b, &(&1["id"] == message["id"]))

    assert {:ok, inbox_parent} = Agent.family_inbox(parent)
    assert Enum.any?(inbox_parent, &(&1["id"] == message["id"]))

    assert {:ok, inbox_unrelated} = Agent.family_inbox(unrelated)
    assert inbox_unrelated == []

    assert {:ok, inbox_a} = Agent.family_inbox(sibling_a)
    refute Enum.any?(inbox_a, &(&1["id"] == message["id"]))

    assert {:error, :not_family} = Agent.family_send(unrelated, "intrusion", to: sibling_b)

    assert {:ok, direct} = Agent.family_send(sibling_a, "just you", to: sibling_b)

    assert {:ok, inbox_parent_two} = Agent.family_inbox(parent)
    refute Enum.any?(inbox_parent_two, &(&1["id"] == direct["id"]))

    assert {:error, :not_found} = Agent.family_read(unrelated, message["id"])
    assert {:ok, read} = Agent.family_read(sibling_b, message["id"])
    assert read["read"] == true

    assert {:ok, unread} = Agent.family_read(sibling_b)
    assert Enum.map(unread, & &1["id"]) == [direct["id"]]

    assert {:ok, records} = Journal.Memory.load(parent)
    assert Enum.any?(records, &(&1["kind"] == "family_message"))
    assert Enum.any?(records, &(&1["kind"] == "family_read"))
  end

  test "family messaging is rate limited per sender" do
    put_env(:agent_family_rate_limit, {2, 60_000})
    parent = register_session(unique("rate-parent"))
    child_a = register_session(unique("rate-a"), parent, 1)
    child_b = register_session(unique("rate-b"), parent, 1)

    assert {:ok, _} = Agent.family_send(child_a, "one")
    assert {:ok, _} = Agent.family_send(child_a, "two")
    assert {:error, :rate_limited} = Agent.family_send(child_a, "three")
    assert {:ok, _} = Agent.family_send(child_b, "not limited")
  end

  test "board claims are family-scoped with TTL expiry and reclaim" do
    parent = register_session(unique("board-parent"))
    child_a = register_session(unique("board-a"), parent, 1)
    child_b = register_session(unique("board-b"), parent, 1)
    unrelated = register_session(unique("board-u"))

    assert {:ok, claim} = Agent.board_claim(child_a, "item-1", ttl_ms: 40)
    assert claim["owner"] == child_a
    assert claim["item"] == "item-1"

    assert {:error, :already_claimed} = Agent.board_claim(child_b, "item-1", ttl_ms: 40)
    assert {:ok, [%{"item" => "item-1", "owner" => child_a}]} = Agent.board_list(child_a)
    assert {:ok, []} = Agent.board_list(unrelated)

    # An unrelated family can claim the same board item independently.
    assert {:ok, _other} = Agent.board_claim(unrelated, "item-1", ttl_ms: 5_000)

    Process.sleep(60)

    assert {:ok, reclaimed} = Agent.board_claim(child_b, "item-1", ttl_ms: 5_000)
    assert reclaimed["owner"] == child_b
    assert reclaimed["reclaimed"] == claim["id"]

    assert {:error, :not_owner} = Agent.board_release(child_a, "item-1")
    assert {:ok, _released} = Agent.board_release(child_b, "item-1")
    assert {:ok, []} = Agent.board_list(child_b)

    assert {:ok, records} = Journal.Memory.load(parent)
    assert Enum.any?(records, &(&1["kind"] == "board_claim"))
    assert Enum.any?(records, &(&1["kind"] == "board_release"))
  end

  test "family messages and claims are readable by a fresh process from the journal" do
    put_env(:agent_board_claim_ttl_ms, 5_000)
    parent = register_session(unique("durable-parent"))
    child_a = register_session(unique("durable-a"), parent, 1)
    child_b = register_session(unique("durable-b"), parent, 1)

    assert {:ok, message} = Agent.family_send(child_a, "after restart")
    assert {:ok, claim} = Agent.board_claim(child_a, "durable-item")

    # No process holds family state: a separate task reads only the journal.
    task =
      Task.async(fn ->
        {Agent.family_inbox(child_b), Agent.board_list(child_b)}
      end)

    assert {{:ok, [%{"id" => id}]}, {:ok, [%{"item" => "durable-item", "owner" => child_a}]}} =
             Task.await(task)

    assert id == message["id"]
    assert claim["owner"] == child_a
  end

  # ------------------------------------------------------------------

  defp scripted(script) do
    start_supervised!({Scripted, script})
    put_env(:agent_provider, Scripted)
  end

  defp yield_call(id, args) do
    {:ok,
     %{
       stop: "tool_use",
       text: nil,
       calls: [%{id: id, name: "yield", args: args}],
       usage: nil
     }}
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp context(overrides \\ []) do
    Map.merge(
      %{
        session_id: unique("parent"),
        turn: 1,
        principal: "operator",
        kind: "primary",
        depth: 0,
        tools: ["delegate"]
      },
      Map.new(overrides)
    )
    |> Map.update!(:tools, fn tools -> Enum.map(tools, &granted/1) end)
  end

  defp granted(%{} = tool), do: tool

  defp granted(name),
    do: Enum.find(Application.fetch_env!(:cosmo_host, :agent_tools), &(&1.name == name))

  defp register_session(id, parent \\ nil, depth \\ 0) do
    kind = if parent, do: "child", else: "primary"

    :ok =
      Journal.Memory.append(id, [
        %{
          "kind" => "session",
          "seq" => 1,
          "turn" => 0,
          "at" => DateTime.to_iso8601(DateTime.utc_now()),
          "title" => "t",
          "owner" => "operator",
          "kind_of" => kind,
          "depth" => depth,
          "parent" => parent,
          "tools" => [],
          "decisions" => %{},
          "links" => []
        }
      ])

    id
  end

  defp unique(prefix), do: "agt-#{prefix}-#{System.unique_integer([:positive])}"

  defp eventually(fun, attempts \\ 200) do
    cond do
      fun.() ->
        :ok

      attempts == 0 ->
        flunk("condition never held")

      true ->
        Process.sleep(10)
        eventually(fun, attempts - 1)
    end
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end
end
