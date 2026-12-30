defmodule CosmoHost.Agent.SessionTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted

  defmodule HangingProvider do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(_request, _reply_to, _ref) do
      {:ok, pid} =
        Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
          receive do
            :agent_cancel -> :ok
          end
        end)

      send(
        Application.fetch_env!(:cosmo_host, :hanging_provider_test_pid),
        {:hanging_worker, pid}
      )

      {:started, pid}
    end
  end

  defp tool(name, class, decision, run) do
    %{
      name: name,
      class: class,
      decision: decision,
      interruptible: false,
      ends_turn: false,
      required: [],
      description: name,
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: run
    }
  end

  defp tools do
    test = self()

    [
      tool("echo", "read", "allow", fn args, _ctx -> {:ok, args["text"]} end),
      tool("deploy", "execute", "ask", fn _args, _ctx ->
        send(test, :deployed)
        {:ok, "deployed"}
      end),
      tool("post", "external", "allow", fn _args, _ctx ->
        send(test, :posted)
        {:ok, "posted"}
      end),
      tool("wait", "execute", "allow", fn _args, _ctx ->
        send(test, {:waiting, self()})

        receive do
          :go -> {:ok, "went"}
        end
      end),
      tool("block", "execute", "allow", fn _args, _ctx ->
        send(test, {:blocking, self()})

        receive do
          :never -> {:ok, "never"}
        end
      end)
    ]
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp use_tool(name, args \\ %{}) do
    call = %{id: "c1", name: name, args: args}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end

  defp start(script) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: tools(),
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _input} = Agent.submit(id, "go")
    id
  end

  # A session journal left by a host that stopped mid-turn.
  defp unfinished_turn(last) do
    input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}

    [
      %{"kind" => "session", "turn" => 0, "title" => "t", "owner" => "operator", "tools" => []},
      Map.merge(input, %{"kind" => "queued", "turn" => 0}),
      %{"kind" => "turn_start", "turn" => 1, "node_id" => "agent-x/turn-1"},
      Map.merge(input, %{"kind" => "input", "turn" => 1})
    ] ++ last
  end

  defp seed(records) do
    start_supervised!({Scripted, [reply("again")]})
    id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    stamped =
      for {record, seq} <- Enum.with_index(records, 1),
          do: Map.merge(record, %{"seq" => seq, "at" => "2026-01-01T00:00:00Z"})

    :ok = Journal.Memory.append(id, stamped)
    :ok = Agent.subscribe(id)

    {:ok, _pid} =
      Agent.revive(id, provider: Scripted, journal: Journal.Memory, graph: Graph.Memory)

    id
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 2_000
    entry
  end

  defp await_approval(id) do
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000
  end

  defp entries(id, kind) do
    {:ok, transcript} = Agent.transcript(id)
    Enum.filter(transcript, &(&1["kind"] == kind))
  end

  # The node is written after the journal: let the session finish its work first.
  defp graph_ops(id) do
    {:ok, _status} = Agent.status(id)
    Enum.map(Graph.Memory.calls(id), &elem(&1, 0))
  end

  test "a text reply lands the turn" do
    id = start([reply("hi")])

    assert %{"reason" => "text_response", "completed" => true} = turn_end(id)
    assert {:ok, %{"state" => "idle", "turn" => 1}} = Agent.status(id)
    assert [%{"content" => "go"}] = entries(id, "input")
    assert [%{"text" => "hi", "calls" => []}] = entries(id, "assistant")
    assert graph_ops(id) == [:open_turn, :land]
  end

  test "a read call runs and its output reaches the model" do
    id = start([use_tool("echo", %{"text" => "pong"}), reply("done")])

    assert %{"completed" => true} = turn_end(id)
    assert [%{"status" => "ok", "content" => "pong"}] = entries(id, "tool_result")
    assert [_first, second] = Scripted.requests()
    assert %{role: "tool", call_id: "c1", content: "pong", ok: true} = List.last(second.messages)
  end

  test "an asking call waits for the operator and runs once approved" do
    id = start([use_tool("deploy"), reply("done")])
    await_approval(id)

    assert {:ok, %{"state" => "awaiting_approval", "pending_approvals" => [%{"id" => "c1"}]}} =
             Agent.status(id)

    assert {:error, :operator_only} = Agent.answer_approval(id, "c1", true, principal: "model")
    assert {:error, :operator_only} = Agent.answer_approval(id, "c1", true)
    refute_received :deployed

    assert :ok = Agent.answer_approval(id, "c1", true, principal: "operator")
    assert %{"completed" => true} = turn_end(id)
    assert_received :deployed
    assert [%{"status" => "ok", "content" => "deployed"}] = entries(id, "tool_result")
    assert graph_ops(id) == [:open_turn, :gate, :answer_gate, :land]
  end

  test "answering a call that is not yet asked about leaves the gate alone" do
    two = %{
      id: "c1",
      name: "deploy",
      args: %{}
    }

    script = [
      {:ok,
       %{
         stop: "tool_use",
         text: nil,
         calls: [two, %{two | id: "c2"}],
         usage: nil
       }},
      reply("done")
    ]

    id = start(script)
    await_approval(id)
    ops_before = graph_ops(id)

    assert {:error, :unknown_call} = Agent.answer_approval(id, "c2", true, principal: "operator")
    assert {:ok, %{"pending_approvals" => [%{"id" => "c1"}]}} = Agent.status(id)
    assert graph_ops(id) == ops_before

    assert :ok = Agent.answer_approval(id, "c1", true, principal: "operator")
    assert_receive :deployed, 2_000
    await_approval(id)
    assert :ok = Agent.answer_approval(id, "c2", false, principal: "operator")
    assert %{"completed" => true} = turn_end(id)
  end

  test "oversized call args are capped before journalling" do
    id = start([use_tool("echo", %{"text" => String.duplicate("x", 300_000)}), reply("done")])

    assert %{"completed" => true} = turn_end(id)
    assert [%{"calls" => [%{"args" => args}]} | _] = entries(id, "assistant")
    assert byte_size(Jason.encode!(args)) <= 65_536
  end

  test "a denied call is not executed" do
    id = start([use_tool("deploy"), reply("fine")])
    await_approval(id)

    assert :ok = Agent.answer_approval(id, "c1", false, principal: "operator")
    assert %{"completed" => true} = turn_end(id)
    refute_received :deployed

    assert [%{"status" => "not_executed", "why" => "denied"}] = entries(id, "tool_result")
  end

  # Origin: wanda. The host's "allow" does not reach outside: the core asks every time.
  test "an external action declared allowed still asks and a refusal runs nothing" do
    id = start([use_tool("post"), reply("fine")])
    await_approval(id)
    refute_received :posted

    assert :ok = Agent.answer_approval(id, "c1", false, principal: "operator")
    assert %{"completed" => true} = turn_end(id)
    refute_received :posted

    assert [%{"status" => "not_executed", "why" => "denied"}] = entries(id, "tool_result")
  end

  test "an unknown tool is reported to the model" do
    id = start([use_tool("nope"), reply("sorry")])

    assert %{"completed" => true} = turn_end(id)

    assert [%{"status" => "not_executed", "why" => "unknown_tool"}] =
             entries(id, "tool_result")
  end

  test "provider capacity holds the turn and retries" do
    id = start([{:error, {:capacity, "busy"}}, reply("later")])

    assert %{"completed" => true} = turn_end(id)
    assert length(Scripted.requests()) == 2
    assert graph_ops(id) == [:open_turn, :hold, :resume, :land]
  end

  test "a provider error ends the turn and the session lives on" do
    id = start([{:error, :boom}])
    pid = Agent.whereis(id)

    assert %{"reason" => "provider_failed", "completed" => false} = turn_end(id)
    assert {:ok, %{"state" => "idle", "last_reason" => "provider_failed"}} = Agent.status(id)
    assert Agent.whereis(id) == pid
    assert graph_ops(id) == [:open_turn, :hold]
  end

  test "after provider_failed queued inputs wait for a retry" do
    id = start([use_tool("wait"), {:error, :boom}, reply("more done")])
    assert_receive {:waiting, tool}, 2_000
    {:ok, later} = Agent.submit(id, "later")
    send(tool, :go)

    assert %{"reason" => "provider_failed"} = turn_end(id)
    assert {:ok, %{"state" => "held", "queued" => 1} = status} = Agent.status(id)
    assert status["held_reason"] =~ "provider_failed"
    assert length(Scripted.requests()) == 2

    assert {:ok, %{"input_id" => nil}} = Agent.retry(id)
    assert %{"completed" => true} = turn_end(id)
    assert Enum.any?(entries(id, "input"), &(&1["id"] == later))
  end

  test "a withdrawn follow-up never reaches the running turn" do
    id = start([use_tool("wait"), reply("done"), reply("never")])
    assert_receive {:waiting, tool}, 2_000
    {:ok, oops} = Agent.submit(id, "oops")

    assert :ok = Agent.withdraw(id, oops)
    send(tool, :go)

    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)
    assert [%{"content" => "go"}] = entries(id, "input")
    assert length(Scripted.requests()) == 2
    assert {:error, :not_queued} = Agent.withdraw(id, oops)
    [%{"id" => admitted}] = entries(id, "input")
    assert {:error, :not_queued} = Agent.withdraw(id, admitted)
  end

  test "withdrawing steering the kernel holds cancels the turn with it" do
    id = start([use_tool("wait"), reply("never")])
    assert_receive {:waiting, _tool}, 2_000
    {:ok, steer} = Agent.submit(id, "stop that", lane: "steering")

    assert :ok = Agent.withdraw(id, steer)

    assert %{"reason" => "interrupted"} = turn_end(id)
    assert [%{"content" => "go"}] = entries(id, "input")
    assert {:ok, %{"state" => "idle", "queued" => 0}} = Agent.status(id)
  end

  test "secrets are masked in pending approvals and the transcript, not in the journal" do
    token = "ghp_" <> String.duplicate("a1B2", 9)
    id = start([use_tool("deploy", %{"command" => "push " <> token}), reply("done")])
    await_approval(id)

    {:ok, %{"pending_approvals" => pending}} = Agent.status(id)
    assert [%{"args" => %{"command" => command}}] = pending
    refute command =~ token
    assert command =~ "****"
    refute inspect(Agent.transcript(id)) =~ token

    {:ok, records} = Journal.Memory.load(id)
    assert inspect(records, limit: :infinity, printable_limit: :infinity) =~ token
  end

  test "a crash report names the session and not its secrets" do
    token = "ghp_" <> String.duplicate("z9Y8", 9)
    start_supervised!({Scripted, [:hang]})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    {:ok, _} = Agent.submit(id, "use " <> token)
    pid = Agent.whereis(id)
    monitor = Process.monitor(pid)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        GenServer.cast(pid, {:boom, token})
        assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 2_000
        Logger.flush()
      end)

    assert log =~ id
    refute log =~ token
    # Not revived into the next test.
    :ok = CosmoHost.Agent.Reviver.forget(id)
  end

  test "cancel stops the running tool and ends the turn" do
    id = start([use_tool("block")])
    assert_receive {:blocking, worker}, 2_000
    monitor = Process.monitor(worker)

    assert :ok = Agent.cancel(id)
    assert %{"reason" => "interrupted", "completed" => false} = turn_end(id)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 2_000
    assert [%{"status" => "may_have_had_effects"}] = entries(id, "tool_result")
  end

  test "a killed session restarts from the journal and finishes the turn" do
    id = start([use_tool("block"), reply("recovered")])
    assert_receive {:blocking, worker}, 2_000
    monitor = Process.monitor(worker)

    Process.exit(Agent.whereis(id), :kill)

    assert %{"reason" => "text_response", "completed" => true} = turn_end(id)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 2_000
    assert [%{"id" => "c1", "status" => "unknown"}] = entries(id, "tool_result")
    assert %{"text" => "recovered"} = List.last(entries(id, "assistant"))
    assert [_one_input] = entries(id, "input")
  end

  test "a session revived from its journal keeps only its granted tools" do
    previous = Application.get_env(:cosmo_host, :agent_provider)
    Application.put_env(:cosmo_host, :agent_provider, Scripted)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_provider, previous),
        else: Application.delete_env(:cosmo_host, :agent_provider)
    end)

    start_supervised!({Scripted, [use_tool("lead_doctor"), reply("done")]})
    granted = Enum.filter(CosmoHost.Agent.Tools.default(), &(&1.name == "skill_read"))
    {:ok, id} = Agent.open_session(tools: granted)
    :ok = GenServer.stop(Agent.whereis(id))
    :ok = Agent.subscribe(id)

    {:ok, _input} = Agent.submit(id, "go")

    assert %{"completed" => true} = turn_end(id)
    assert [%{"status" => "not_executed", "why" => "unknown_tool"}] = entries(id, "tool_result")
  end

  test "an idle session stops and is revived by the next call" do
    previous = Application.get_env(:cosmo_host, :agent_idle_stop_ms)
    Application.put_env(:cosmo_host, :agent_idle_stop_ms, 20)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_idle_stop_ms, previous),
        else: Application.delete_env(:cosmo_host, :agent_idle_stop_ms)
    end)

    id = start([reply("done")])
    assert %{"completed" => true} = turn_end(id)
    monitor = Process.monitor(Agent.whereis(id))
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 2_000

    assert %{"state" => "idle", "turn" => 1} = Enum.find(Agent.list(), &(&1["id"] == id))
    assert Agent.whereis(id) == nil
    assert {:ok, [_ | _]} = Agent.transcript(id)
  end

  test "an answer to a denied call cannot approve a later call reusing its provider id" do
    id = start([use_tool("deploy"), use_tool("deploy"), reply("done")])
    await_approval(id)
    assert {:ok, %{"pending_approvals" => [%{"id" => first}]}} = Agent.status(id)
    assert :ok = Agent.answer_approval(id, first, false, principal: "operator")

    await_approval(id)
    assert {:ok, %{"pending_approvals" => [%{"id" => second}]}} = Agent.status(id)

    assert {:error, :unknown_call} =
             Agent.answer_approval(id, first, true, principal: "operator")

    refute_received :deployed

    assert :ok = Agent.answer_approval(id, second, true, principal: "operator")
    assert_receive :deployed, 2_000
    assert %{"completed" => true} = turn_end(id)
  end

  test "a restart finishes a cancelled turn without asking the model" do
    id = seed(unfinished_turn([%{"kind" => "cancel", "turn" => 1}]))

    assert %{"completed" => false} = turn_end(id)
    assert Scripted.requests() == []
  end

  test "a restart does not ask again once the closing reply was recorded" do
    closing = %{"kind" => "assistant", "turn" => 1, "text" => "done", "calls" => []}
    id = seed(unfinished_turn([closing]))

    assert %{"completed" => true} = turn_end(id)
    assert Scripted.requests() == []
  end

  test "a revived session asks again for a tool opened as ask" do
    previous = Application.get_env(:cosmo_host, :agent_provider)
    Application.put_env(:cosmo_host, :agent_provider, Scripted)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_provider, previous),
        else: Application.delete_env(:cosmo_host, :agent_provider)
    end)

    start_supervised!(
      {Scripted, [use_tool("skill_read", %{"id" => "commands/audit"}), reply("ok")]}
    )

    granted =
      for tool <- CosmoHost.Agent.Tools.default(),
          tool.name == "skill_read",
          do: %{tool | decision: "ask"}

    {:ok, id} = Agent.open_session(tools: granted)
    :ok = GenServer.stop(Agent.whereis(id))
    :ok = Agent.subscribe(id)
    {:ok, _input} = Agent.submit(id, "go")

    await_approval(id)
    assert :ok = Agent.cancel(id)
  end

  test "a turn the kernel refuses does not start again by itself" do
    bad = %{"id" => "in-1", "lane" => "nowhere", "source" => "operator", "content" => "go"}

    id =
      seed([
        %{"kind" => "session", "turn" => 0, "title" => "t", "owner" => "operator", "tools" => []},
        Map.merge(bad, %{"kind" => "queued", "turn" => 0})
      ])

    assert %{"reason" => "kernel_refused"} = turn_end(id)
    refute_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 200
  end

  test "a title with control characters is refused" do
    assert {:error, :invalid_title} =
             Agent.open_session(title: "a\0", journal: Journal.Memory, graph: Graph.Memory)
  end

  test "agent gates are not answered from the harness surfaces" do
    assert {:refused, why} = CosmoHost.Harness.answer_gate("agent-agt-x/turn-1", "approve")
    assert why =~ "/console/agents"
  end

  test "repeated capacity failures hold the node again after each resume" do
    id =
      start([
        {:error, {:capacity, "busy"}},
        {:error, {:capacity, "busy"}},
        reply("later")
      ])

    assert %{"completed" => true} = turn_end(id)
    assert graph_ops(id) == [:open_turn, :hold, :resume, :hold, :resume, :land]
  end

  test "cancel stops the provider task, freeing its slot" do
    Application.put_env(:cosmo_host, :hanging_provider_test_pid, self())
    on_exit(fn -> Application.delete_env(:cosmo_host, :hanging_provider_test_pid) end)

    {:ok, id} =
      Agent.open_session(
        provider: HangingProvider,
        tools: tools(),
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _input} = Agent.submit(id, "go")
    assert_receive {:hanging_worker, worker}, 2_000
    monitor = Process.monitor(worker)

    assert :ok = Agent.cancel(id)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 2_000
  end

  test "list reports a stopped session without reviving it" do
    id = start([reply("hi")])
    assert %{"completed" => true} = turn_end(id)
    :ok = GenServer.stop(Agent.whereis(id))

    assert Agent.whereis(id) == nil
    assert Enum.any?(Agent.list(), &(&1["id"] == id and &1["state"] == "idle"))
    assert Agent.whereis(id) == nil
  end

  test "unknown sessions return :not_found instead of exiting the caller" do
    assert {:error, :not_found} = Agent.status("agt-0000000000000000")
    assert {:error, :not_found} = Agent.submit("agt-0000000000000000", "go")
  end

  test "unfinished?/1 finds turns without an end and unadmitted inputs" do
    alias CosmoHost.Agent.Reviver

    turn = [
      %{"kind" => "queued", "id" => "in-1", "turn" => 0},
      %{"kind" => "turn_start", "turn" => 1},
      %{"kind" => "input", "id" => "in-1", "turn" => 1}
    ]

    assert Reviver.unfinished?(turn)
    refute Reviver.unfinished?(turn ++ [%{"kind" => "turn_end", "turn" => 1}])
    assert Reviver.unfinished?([%{"kind" => "queued", "id" => "in-2", "turn" => 0}])
    refute Reviver.unfinished?([%{"kind" => "session", "turn" => 0}])
  end

  test "a failed dispatch is asked again once, under a new attempt" do
    failed = {:error, {:dispatch_failed, "dsp-1", "FAILED"}}
    id = start([failed, reply("back")])

    assert %{"completed" => true} = turn_end(id)
    assert [%{attempt: 0}, %{attempt: 1}] = Scripted.requests()
  end

  test "a dispatch that fails twice ends the turn" do
    failed = {:error, {:dispatch_failed, "dsp-1", "failed"}}
    id = start([failed, failed, reply("never")])

    assert %{"reason" => "provider_failed"} = turn_end(id)
    assert length(Scripted.requests()) == 2
  end

  test "a cancelled dispatch is not asked again" do
    id = start([{:error, {:dispatch_failed, "dsp-1", "CANCELLED"}}, reply("never")])

    assert %{"reason" => "provider_failed"} = turn_end(id)
    assert length(Scripted.requests()) == 1
  end

  test "a lost submit is retried as the same attempt, a dead dispatch is not" do
    lost = {:error, {:submit_failed, :transport}}
    id = start([lost, {:error, :unavailable}, reply("back")])

    assert %{"completed" => true} = turn_end(id)
    assert [%{attempt: 0}, %{attempt: 0}, %{attempt: 1}] = Scripted.requests()
  end

  test "a restart does not reuse the attempt of a failed dispatch" do
    id = seed(unfinished_turn([%{"kind" => "dispatch_failed", "turn" => 1}]))

    assert %{"completed" => true} = turn_end(id)
    assert [%{attempt: 1}] = Scripted.requests()
  end

  test "an unreadable reply is asked again, told why" do
    id = start([{:error, :unparseable_reply}, reply("back")])

    assert %{"completed" => true} = turn_end(id)
    assert [first, %{correction: true, attempt: 1}] = Scripted.requests()
    refute Map.has_key?(first, :correction)
  end

  test "three unreadable replies end the turn" do
    bad = {:error, :unparseable_reply}
    id = start([bad, bad, bad, reply("never")])

    assert %{"reason" => "provider_failed"} = turn_end(id)
    assert [%{attempt: 0}, %{attempt: 1}, %{attempt: 2}] = Scripted.requests()
  end
end
