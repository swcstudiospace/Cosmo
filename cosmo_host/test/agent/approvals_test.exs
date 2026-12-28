defmodule CosmoHost.Agent.ApprovalsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Policy.Rules
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools

  defmodule Slow do
    @behaviour CosmoHost.Agent.Policy.Rules

    @impl true
    def rules(_opts) do
      receive do
        :never -> {:ok, %{}}
      end
    end
  end

  defmodule Staging do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def before_tool(%{name: "deploy"}, _context), do: {:rewrite, %{"env" => "staging"}}
    def before_tool(_call, _context), do: :cont
  end

  defmodule NoDeploy do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def before_tool(%{name: "deploy"}, _context), do: {:deny, "not today"}
    def before_tool(_call, _context), do: :cont
  end

  defmodule AskEcho do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def before_tool(%{name: "echo"}, _context), do: {:ask, "echo is loud"}
    def before_tool(_call, _context), do: :cont
  end

  defp tool(name, class, decision) do
    test = self()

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
      run: fn _args, _ctx ->
        send(test, {:ran, name})
        {:ok, name <> " ran"}
      end
    }
  end

  defp tools do
    [
      tool("echo", "read", "allow"),
      tool("edit", "write", "allow"),
      tool("deploy", "execute", "ask"),
      tool("post", "external", "allow")
    ] ++ Tools.Plan.tools()
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp use_tool(name, args \\ %{}) do
    call = %{id: "c1", name: name, args: args}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end

  defp open(script, opts) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      [provider: Scripted, tools: tools(), journal: Journal.Memory, graph: Graph.Memory]
      |> Keyword.merge(opts)
      |> Agent.open_session()

    :ok = Agent.subscribe(id)
    id
  end

  defp start(script, opts \\ []) do
    id = open(script, opts)
    {:ok, _} = Agent.submit(id, "go")
    id
  end

  defp restart(id, opts \\ []) do
    :ok = GenServer.stop(Agent.whereis(id))
    revive(id, opts)
  end

  defp revive(id, opts) do
    {:ok, _pid} =
      Agent.revive(
        id,
        [provider: Scripted, tools: tools(), journal: Journal.Memory, graph: Graph.Memory] ++
          opts
      )

    id
  end

  defp await_approval(id),
    do: assert_receive({:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000)

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 5_000
    entry
  end

  defp entries(id, kind) do
    {:ok, transcript} = Agent.transcript(id)
    Enum.filter(transcript, &(&1["kind"] == kind))
  end

  defp answer(id, approved),
    do: Agent.answer_approval(id, "c1", approved, principal: "operator")

  defp put_rules(value) do
    Application.put_env(:cosmo_host, :agent_rules, value)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_rules) end)
  end

  defp rules_file(text) do
    path = Path.join(System.tmp_dir!(), "agent-rules-#{System.unique_integer([:positive])}.json")
    File.write!(path, text)
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "the rules file" do
    test "unreadable and malformed rules cannot be read" do
      assert {:error, :enoent} = Rules.read("/nonexistent/agent-rules.json")
      assert {:error, :relative_path} = Rules.read("agent-rules.json")
      assert {:error, _} = Rules.read(System.tmp_dir!())

      for text <- [
            "",
            "{",
            ~s({"tools": {"echo": "maybe"}}),
            ~s({"tools": []}),
            ~s({"tools": {}, "more": 1}),
            ~s({"tools": {"echo": "deny", "echo": "allow"}}),
            ~s({"tools": {}} trailing),
            String.duplicate(" ", 70_000) <> ~s({"tools": {}})
          ] do
        assert {:error, _} = Rules.read(rules_file(text)), "read: #{String.slice(text, 0, 60)}"
      end

      assert {:ok, %{"echo" => "ask"}} = Rules.read(rules_file(~s({"tools": {"echo": "ask"}})))
      assert Enum.all?(Rules.apply_to(tools(), "/nonexistent"), &(&1.decision == "deny"))
    end

    test "an empty source is no rules file" do
      assert Rules.apply_to(tools(), "") == Rules.apply_to(tools(), nil)
      assert {:ok, %{}} = Rules.read("")
    end

    test "a source that does not answer in time denies every tool" do
      assert Enum.all?(Rules.apply_to(tools(), {Slow, nil}), &(&1.decision == "deny"))
    end

    test "rules that cannot be read deny even a read call" do
      put_rules(rules_file("not json"))
      id = start([use_tool("echo"), reply("ok")])

      assert %{"completed" => true} = turn_end(id)
      assert [%{"status" => "not_executed", "why" => "denied"}] = entries(id, "tool_result")
      refute_received {:ran, "echo"}
    end

    test "rules the agent's own tools could rewrite are refused" do
      dir = Path.join(System.tmp_dir!(), "agent-ws-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(dir, "ws/conf"))
      on_exit(fn -> File.rm_rf(dir) end)
      previous = Application.fetch_env(:cosmo_host, :agent_workspace)
      Application.put_env(:cosmo_host, :agent_workspace, Path.join(dir, "ws"))

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:cosmo_host, :agent_workspace, value)
          :error -> Application.delete_env(:cosmo_host, :agent_workspace)
        end
      end)

      text = ~s({"tools": {}})
      inside = Path.join(dir, "ws/conf/rules.json")
      File.write!(inside, text)
      File.write!(Path.join(dir, "rules.json"), text)
      # A way in from outside, and a way out that the agent could point elsewhere.
      File.ln_s!("ws/conf", Path.join(dir, "linked"))
      File.ln_s!("../rules.json", Path.join(dir, "ws/out.json"))

      for path <- [inside, Path.join(dir, "linked/rules.json"), Path.join(dir, "ws/out.json")] do
        assert {:error, :inside_workspace} = Rules.read(path), path
      end

      assert {:ok, %{}} = Rules.read(Path.join(dir, "rules.json"))

      # Both ends outside, a link in the workspace on the way.
      File.ln_s!(Path.join(dir, "rules.json"), Path.join(dir, "ws/hop"))
      File.ln_s!("ws/hop", Path.join(dir, "through.json"))
      assert {:error, :inside_workspace} = Rules.read(Path.join(dir, "through.json"))

      # A link outside whose relative target climbs back into the workspace.
      File.mkdir_p!(Path.join(dir, "outside"))
      File.ln_s!("../ws/conf/rules.json", Path.join(dir, "outside/climb.json"))
      assert {:error, :inside_workspace} = Rules.read(Path.join(dir, "outside/climb.json"))

      # A hard link in the workspace shares the operator's rules inode.
      hard = Path.join(dir, "operator-rules.json")
      File.write!(hard, text)
      File.ln!(hard, Path.join(dir, "ws/hard-rules.json"))
      assert {:error, :hardlinked} = Rules.read(hard)

      # As many links as the kernel follows, then one more: never read.
      chain = fn name, links ->
        Enum.reduce(1..links, inside, fn n, target ->
          link = Path.join(dir, "#{name}#{n}")
          File.ln_s!(target, link)
          link
        end)
      end

      assert {:error, :inside_workspace} = Rules.read(chain.("a", 40))
      long = chain.("b", 41)
      assert {:error, :eloop} = File.read(long)
      assert {:error, _} = Rules.read(long)
    end

    test "a rule replaces the declared decision" do
      put_rules(rules_file(~s({"tools": {"echo": "ask"}})))
      id = start([use_tool("echo"), reply("ok")])

      await_approval(id)
      refute_received {:ran, "echo"}
      assert :ok = answer(id, true)
      assert %{"completed" => true} = turn_end(id)
      assert_received {:ran, "echo"}
    end

    test "an external action asks even when the rules say allow" do
      put_rules(rules_file(~s({"tools": {"post": "allow"}})))
      id = start([use_tool("post"), reply("ok")])

      await_approval(id)
      refute_received {:ran, "post"}
      assert :ok = answer(id, false)
      assert %{"completed" => true} = turn_end(id)
      refute_received {:ran, "post"}
    end
  end

  describe "plan mode" do
    test "the core denies writes without any guard, and runs reads and the plan" do
      plan = %{"items" => [%{"step" => "look", "status" => "pending"}]}

      script = [
        use_tool("edit"),
        use_tool("echo"),
        use_tool("plan_write", plan),
        reply("planned")
      ]

      id = open(script, hooks: [])
      :ok = Agent.set_mode(id, "plan", principal: "operator")
      {:ok, _} = Agent.submit(id, "go")

      assert %{"completed" => true} = turn_end(id)

      assert [%{"status" => "not_executed", "why" => "denied"}, %{"status" => "ok"}, saved] =
               entries(id, "tool_result")

      assert %{"status" => "ok", "name" => "plan_write"} = saved
      refute_received {:ran, "edit"}
    end

    test "switching to plan mode refuses a call already waiting for approval" do
      id = start([use_tool("deploy"), reply("ok")])

      await_approval(id)
      :ok = Agent.set_mode(id, "plan", principal: "operator")
      assert :ok = answer(id, true)

      assert %{"completed" => true} = turn_end(id)
      assert [%{"status" => "not_executed", "why" => "denied"}] = entries(id, "tool_result")
      refute_received {:ran, "deploy"}
    end
  end

  describe "across a restart" do
    test "a pending approval is listed, keeps its id and runs once when approved" do
      id = start([use_tool("deploy", %{"env" => "prod"}), reply("ok")])
      await_approval(id)
      :ok = GenServer.stop(Agent.whereis(id))

      assert %{"state" => "awaiting_approval", "pending_approvals" => [pending]} =
               Enum.find(Agent.list(), &(&1["id"] == id))

      assert %{"id" => "c1", "name" => "deploy", "args" => %{"env" => "prod"}} = pending

      # A second restart before the answer changes nothing.
      revive(id, [])
      await_approval(id)
      restart(id)
      await_approval(id)
      refute_received {:ran, "deploy"}

      assert :ok = answer(id, true)
      assert %{"completed" => true} = turn_end(id)
      assert_received {:ran, "deploy"}
      refute_received {:ran, "deploy"}

      assert [%{"calls" => [%{"id" => "c1"}]}, %{"calls" => [], "text" => "ok"}] =
               entries(id, "assistant")

      assert [%{"id" => "c1", "status" => "ok"}] = entries(id, "tool_result")
      assert length(Scripted.requests()) == 2
    end

    test "a replay from approval records leaves a started call alone" do
      start_supervised!({Scripted, [reply("ok")]})
      id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}
      started = %{"id" => "c1", "name" => "deploy", "args" => %{}}
      waiting = %{"id" => "c2", "name" => "edit", "args" => %{}}

      # c1 was asked, approved and started. Only c2 waits, and no reply names it.
      records = [
        %{"kind" => "session", "turn" => 0, "tools" => ["deploy", "edit"]},
        Map.put(input, "kind", "queued"),
        %{"kind" => "turn_start", "node_id" => "agent-x/turn-1"},
        Map.put(input, "kind", "input"),
        %{"kind" => "assistant", "text" => "", "calls" => [started]},
        Map.put(started, "kind", "approval"),
        %{"kind" => "approval_answer", "id" => "c1", "approved" => true},
        %{"kind" => "started", "id" => "c1"},
        Map.merge(waiting, %{"kind" => "approval", "hook" => true})
      ]

      stamped =
        for {record, seq} <- Enum.with_index(records, 1),
            do: Map.merge(%{"turn" => 1, "seq" => seq, "at" => "2026-01-01T00:00:00Z"}, record)

      :ok = Journal.Memory.append(id, stamped)
      :ok = Agent.subscribe(id)
      revive(id, [])
      await_approval(id)

      assert {:ok, %{"pending_approvals" => [%{"id" => "c2"}]}} = Agent.status(id)
      assert :ok = Agent.answer_approval(id, "c2", true, principal: "operator")
      assert %{"completed" => true} = turn_end(id)

      assert [%{"id" => "c1", "status" => "unknown"}, %{"id" => "c2", "status" => "ok"}] =
               entries(id, "tool_result")

      assert ["c1", "c2"] =
               for(%{"calls" => calls} <- entries(id, "assistant"), call <- calls, do: call["id"])

      assert_received {:ran, "edit"}
      refute_received {:ran, "deploy"}
    end

    test "every call of a reply with a hook's and the core's question gets one result" do
      calls = [
        %{id: "c1", name: "deploy", args: %{}},
        %{id: "c2", name: "echo", args: %{}}
      ]

      script = [{:ok, %{stop: "tool_use", text: nil, calls: calls, usage: nil}}, reply("ok")]
      id = start(script, hooks: [AskEcho])
      ask = fn call -> Agent.answer_approval(id, call, true, principal: "operator") end

      # The hook asks about c2 before the reply is journalled, the core about c1 after.
      await_approval(id)
      assert :ok = ask.("c2")
      await_approval(id)
      assert {:ok, %{"pending_approvals" => [%{"id" => "c1"}]}} = Agent.status(id)
      assert [%{"calls" => [%{"id" => "c1"}, %{"id" => "c2"}]}] = entries(id, "assistant")

      restart(id, hooks: [AskEcho])
      await_approval(id)
      assert {:ok, %{"pending_approvals" => [%{"id" => "c2"}]}} = Agent.status(id)
      assert :ok = ask.("c2")
      await_approval(id)
      assert :ok = ask.("c1")
      assert %{"completed" => true} = turn_end(id)

      assert [%{"id" => "c1", "status" => "ok"}, %{"id" => "c2", "status" => "ok"}] =
               entries(id, "tool_result")

      assert_received {:ran, "deploy"}
      assert_received {:ran, "echo"}
      refute_received {:ran, _}
    end

    test "a call shown before a restart is asked again though rules and hooks now allow it" do
      id = start([use_tool("deploy"), reply("ok")])
      await_approval(id)

      # Durable by the time the operator hears of it.
      {:ok, records} = Journal.Memory.load(id)
      assert Enum.any?(records, &match?(%{"kind" => "approval", "id" => "c1"}, &1))

      put_rules(rules_file(~s({"tools": {"deploy": "allow"}})))
      restart(id, hooks: [])
      await_approval(id)
      refute_received {:ran, "deploy"}

      assert {:ok, %{"pending_approvals" => [%{"id" => "c1"}]}} = Agent.status(id)
      assert :ok = answer(id, false)
      assert %{"completed" => true} = turn_end(id)
      refute_received {:ran, "deploy"}
    end

    test "an approved call that had not started is reported, not run" do
      start_supervised!({Scripted, [reply("ok")]})
      id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}
      call = %{"id" => "c1", "name" => "deploy", "args" => %{}}

      # The host stopped between the operator's answer and the start of the call.
      records = [
        %{"kind" => "session", "turn" => 0, "tools" => ["deploy"]},
        Map.put(input, "kind", "queued"),
        %{"kind" => "turn_start", "node_id" => "agent-x/turn-1"},
        Map.put(input, "kind", "input"),
        %{"kind" => "assistant", "text" => "", "calls" => [call]},
        Map.put(call, "kind", "approval"),
        %{"kind" => "approval_answer", "id" => "c1", "approved" => true}
      ]

      stamped =
        for {record, seq} <- Enum.with_index(records, 1),
            do: Map.merge(%{"turn" => 1, "seq" => seq, "at" => "2026-01-01T00:00:00Z"}, record)

      :ok = Journal.Memory.append(id, stamped)
      :ok = Agent.subscribe(id)
      revive(id, [])

      assert %{"completed" => true} = turn_end(id)

      assert [%{"id" => "c1", "status" => "not_executed", "why" => "skipped"}] =
               entries(id, "tool_result")

      refute_received {:ran, "deploy"}
      assert [_the_model_hears_of_it] = Scripted.requests()
    end

    test "a replay keeps rewritten arguments and applies a new refusal" do
      call = use_tool("deploy", %{"env" => "prod"})
      id = start([call, reply("ok")], hooks: [Staging])
      await_approval(id)

      restart(id, hooks: [])
      await_approval(id)

      assert {:ok, %{"pending_approvals" => [%{"args" => %{"env" => "staging"}}]}} =
               Agent.status(id)

      restart(id, hooks: [NoDeploy])
      assert %{"completed" => true} = turn_end(id)

      assert [%{"status" => "not_executed", "content" => content}] = entries(id, "tool_result")
      assert content =~ "not today"
      refute_received {:ran, "deploy"}
    end

    test "a replay keeps a hook-asked call that the recorded reply does not name" do
      start_supervised!({Scripted, [reply("ok")]})
      id = "agt-partial-#{System.unique_integer([:positive])}"
      input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}
      recorded = %{"id" => "c1", "name" => "echo", "args" => %{}}

      asked = %{
        "id" => "c2",
        "name" => "deploy",
        "args" => %{},
        "kind" => "approval",
        "hook" => true
      }

      records = [
        %{"kind" => "session", "turn" => 0, "tools" => ["echo", "deploy"]},
        Map.put(input, "kind", "queued"),
        %{"kind" => "turn_start", "node_id" => "agent-x/turn-1"},
        Map.put(input, "kind", "input"),
        %{"kind" => "assistant", "text" => "", "calls" => [recorded]},
        asked
      ]

      stamped =
        for {record, seq} <- Enum.with_index(records, 1),
            do: Map.merge(%{"turn" => 1, "seq" => seq, "at" => "2026-01-01T00:00:00Z"}, record)

      :ok = Journal.Memory.append(id, stamped)
      :ok = Agent.subscribe(id)
      revive(id, [])
      await_approval(id)
      assert :ok = Agent.answer_approval(id, "c2", true, principal: "operator")
      assert %{"completed" => true} = turn_end(id)

      assert [%{"id" => "c1", "status" => "ok"}, %{"id" => "c2", "status" => "ok"}] =
               entries(id, "tool_result")

      assert_received {:ran, "echo"}
      assert_received {:ran, "deploy"}
    end

    test "a replay applies rules that now deny the call" do
      id = start([use_tool("deploy"), reply("ok")])
      await_approval(id)

      put_rules(rules_file(~s({"tools": {"deploy": "deny"}})))
      restart(id, hooks: [])
      assert %{"completed" => true} = turn_end(id)

      assert [%{"status" => "not_executed", "why" => "denied"}] = entries(id, "tool_result")
      refute_received {:ran, "deploy"}
    end

    test "denying records the refusal" do
      id = start([use_tool("deploy"), reply("ok")])
      await_approval(id)
      restart(id)
      await_approval(id)

      assert :ok = answer(id, false)
      assert %{"completed" => true} = turn_end(id)

      assert [%{"status" => "not_executed", "why" => "denied", "content" => content}] =
               entries(id, "tool_result")

      assert content =~ "the operator rejected it"
      refute_received {:ran, "deploy"}
    end

    test "a call a guard asked about is asked again even without that guard" do
      id = start([use_tool("echo"), reply("ok")], hooks: [AskEcho])
      await_approval(id)
      restart(id, hooks: [])
      await_approval(id)
      refute_received {:ran, "echo"}

      assert :ok = answer(id, true)
      assert %{"completed" => true} = turn_end(id)
      assert_received {:ran, "echo"}
      assert [%{"calls" => [%{"id" => "c1"}]}, %{"calls" => []}] = entries(id, "assistant")
      assert [%{"status" => "ok"}] = entries(id, "tool_result")
    end
  end
end
