defmodule CosmoHost.Agent.OrderedDispatchTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{EffectFence, Graph, Journal, ToolPlanner}
  alias CosmoHost.Agent.Provider.Prompt
  alias CosmoHost.Agent.Tools

  # Reply script held outside the session process, keyed by session id.
  defmodule OwnScript do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(%{session_id: id}, reply_to, ref) do
      {entry, rest} =
        List.pop_at(
          :persistent_term.get({__MODULE__, id}, []),
          0,
          {:error, :script_exhausted}
        )

      :persistent_term.put({__MODULE__, id}, rest)
      send(reply_to, {:agent_model, ref, entry})
      :ok
    end
  end

  defp tool(name, class, decision, run, opts \\ []) do
    Map.merge(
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
      },
      Map.new(opts)
    )
  end

  defp blocking_tool(name, test, opts \\ []) do
    tool(
      name,
      "read",
      "allow",
      fn args, _ctx ->
        send(test, {:started, name, self(), args})

        receive do
          {:finish, result} -> {:ok, result}
        end
      end,
      opts
    )
  end

  defp call(id, name, args), do: %{id: id, name: name, args: args}
  defp use_calls(calls), do: {:ok, %{stop: "tool_use", text: nil, calls: calls, usage: nil}}
  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp open_session(tools, script, opts) do
    {:ok, id} =
      [provider: OwnScript, tools: tools, journal: Journal.Memory, graph: Graph.Memory]
      |> Keyword.merge(opts)
      |> Agent.open_session()

    :persistent_term.put({OwnScript, id}, script)
    on_exit(fn -> :persistent_term.erase({OwnScript, id}) end)
    :ok = Agent.subscribe(id)
    id
  end

  defp start_session(tools, script, opts \\ []) do
    id = open_session(tools, script, opts)
    {:ok, _input} = Agent.submit(id, "go")
    id
  end

  defp seed_session(records) do
    id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    stamped =
      for {record, seq} <- Enum.with_index(records, 1),
          do: Map.merge(%{"seq" => seq, "at" => "2026-01-01T00:00:00Z"}, record)

    :ok = Journal.Memory.append(id, stamped)
    :ok = Agent.subscribe(id)
    id
  end

  defp revive_session(id, tools, script) do
    :persistent_term.put({OwnScript, id}, script)
    on_exit(fn -> :persistent_term.erase({OwnScript, id}) end)

    {:ok, _pid} =
      Agent.revive(id,
        provider: OwnScript,
        tools: tools,
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    id
  end

  defp unknown_records(call, tools \\ nil) do
    call = Map.new(call, fn {key, value} -> {to_string(key), value} end)
    input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}

    [
      %{
        "kind" => "session",
        "turn" => 0,
        "title" => "t",
        "owner" => "operator",
        "tools" => tools || [call["name"]]
      },
      Map.merge(input, %{"kind" => "queued", "turn" => 0}),
      %{"kind" => "turn_start", "turn" => 1, "node_id" => "n1"},
      Map.merge(input, %{"kind" => "input", "turn" => 1}),
      %{"kind" => "assistant", "turn" => 1, "text" => "", "calls" => [call]},
      %{"kind" => "started", "turn" => 1, "id" => call["id"]}
    ]
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 5_000
    entry
  end

  defp records(id) do
    {:ok, records} = Journal.Memory.load(id)
    records
  end

  defp of_kind(id, kind), do: Enum.filter(records(id), &(&1["kind"] == kind))

  defp status(id) do
    {:ok, status} = Agent.status(id)
    status
  end

  defp eventually(check, tries \\ 200) do
    cond do
      check.() ->
        :ok

      tries == 0 ->
        flunk("condition never held")

      true ->
        Process.sleep(10)
        eventually(check, tries - 1)
    end
  end

  describe "planner" do
    test "keeps readers parallel and makes writers, unknown, invalid args, and asks sequential barriers" do
      tools = [
        %{name: "read_a", class: "read", decision: "allow"},
        %{name: "read_b", class: "read", decision: "allow"},
        %{name: "ask_read", class: "read", decision: "ask"},
        %{name: "write_a", class: "write", decision: "allow"},
        %{name: "exec_a", class: "execute", decision: "allow"},
        %{name: "ext_a", class: "external", decision: "allow"}
      ]

      context = %{tools: tools, workspace: "/repo"}

      c1 = call("c1", "read_a", %{"path" => "./a/../b/"})
      c2 = call("c2", "read_b", %{"path" => "b"})
      c3 = call("c3", "write_a", %{"path" => "b"})
      c4 = call("c4", "read_a", %{"path" => "c"})
      c5 = call("c5", "ask_read", %{})
      c6 = call("c6", "read_b", %{})
      c7 = call("c7", "unknown_tool", %{})
      c8 = call("c8", "read_a", "not a map")
      c9 = call("c9", "exec_a", %{})
      c10 = call("c10", "read_a", %{})
      c11 = call("c11", "read_b", %{})

      calls = [c1, c2, c3, c4, c5, c6, c7, c8, c9, c10, c11]

      assert [
               {:parallel, [^c1, ^c2]},
               {:sequential, [^c3]},
               {:sequential, [^c4]},
               {:sequential, [^c5]},
               {:sequential, [^c6]},
               {:sequential, [^c7]},
               {:sequential, [^c8]},
               {:sequential, [^c9]},
               {:parallel, [^c10, ^c11]}
             ] = ToolPlanner.plan(calls, context)

      assert [{:parallel, [^c10, ^c11]}] = ToolPlanner.plan([c10, c11], context)
      assert [{:sequential, [^c10]}] = ToolPlanner.plan([c10], context)

      assert [{:sequential, [^c1]}] =
               ToolPlanner.plan([c1], %{tools: %{"read_a" => "read"}, workspace: "/repo"})

      assert [{:sequential, [^c1]}] =
               ToolPlanner.plan([c1], %{
                 tools: tools,
                 workspace: "/repo",
                 interactive_tools: ["read_a"]
               })
    end

    test "canonical paths and digests normalize paths and strip intent" do
      context = %{workspace: "/repo/ws"}

      assert ToolPlanner.canonical_paths(%{"path" => "./src/../lib/./a.ex/"}, context) == [
               "/repo/ws/lib/a.ex"
             ]

      assert ToolPlanner.canonical_paths(
               %{"files" => ["a/./b", "c/../d/"]},
               context
             ) == ["/repo/ws/a/b", "/repo/ws/d"]

      assert ToolPlanner.canonical_paths(
               %{"cwd" => "../up", "target" => "/abs/"},
               context
             ) == ["/abs", "/repo/up"]

      assert ToolPlanner.canonical_paths(%{"text" => "keep"}, context) == []

      assert ToolPlanner.canonical_args(
               %{"path" => "./a//b/", "text" => "./not-a-path"},
               context
             ) == %{"path" => "/repo/ws/a/b", "text" => "./not-a-path"}

      d1 = ToolPlanner.digest("write", %{"path" => "./a/../b.txt", "i" => "first"}, context)
      d2 = ToolPlanner.digest("write", %{"path" => "b.txt"}, context)
      d3 = ToolPlanner.digest("write", %{"path" => "b.txt", "content" => "x"}, context)

      assert d1 =~ ~r/\A[0-9a-f]{24}\z/
      assert d1 == d2
      refute d2 == d3
      refute d3 == ToolPlanner.digest("read", %{"path" => "b.txt", "content" => "x"}, context)

      assert ToolPlanner.intent(%{"i" => "  check the file  "}) == {:ok, "check the file"}
      assert ToolPlanner.intent(%{"i" => 42}) == {:error, :not_string}

      assert ToolPlanner.intent(%{"i" => String.duplicate("x", 501)}) ==
               {:error, :too_long}

      assert ToolPlanner.strip_intent(%{"path" => "a", "i" => "x", "intent" => "y"}) ==
               %{"path" => "a"}

      assert {:ok, %{"path" => "a"}, "check"} =
               ToolPlanner.split_intent(%{"path" => "a", "i" => "check"})
    end
  end

  describe "ordered session dispatch" do
    test "outcomes and tool results are emitted in call order when tools finish out of order" do
      test = self()

      tools = [
        blocking_tool("read_one", test),
        blocking_tool("read_two", test)
      ]

      calls = [
        call("c1", "read_one", %{"path" => "/one"}),
        call("c2", "read_two", %{"path" => "/two"})
      ]

      id = start_session(tools, [use_calls(calls), reply("done")])

      assert_receive {:started, "read_one", worker1, _args}, 2_000
      assert_receive {:started, "read_two", worker2, _args}, 2_000

      # Release the later call first; its outcome must wait behind c1.
      send(worker2, {:finish, "two done"})

      eventually(fn ->
        state = :sys.get_state(Agent.whereis(id))
        Map.has_key?(state.turn.pending_outcomes, "c2")
      end)

      assert of_kind(id, "outcome") == []

      send(worker1, {:finish, "one done"})
      assert %{"completed" => true} = turn_end(id)

      outcomes = of_kind(id, "outcome")
      assert Enum.map(outcomes, & &1["id"]) == ["c1", "c2"]
      assert Enum.map(outcomes, & &1["content"]) == ["one done", "two done"]

      {:ok, transcript} = Agent.transcript(id)
      results = Enum.filter(transcript, &(&1["kind"] == "tool_result"))
      assert Enum.map(results, & &1["id"]) == ["c1", "c2"]

      assert_receive {:agent_event, ^id, %{"kind" => "tool_result", "id" => "c1"}}, 2_000
      assert_receive {:agent_event, ^id, %{"kind" => "tool_result", "id" => "c2"}}, 2_000
    end

    test "a parallel reader segment settles before the next write segment starts" do
      test = self()

      write =
        tool("write_one", "write", "allow", fn _args, _ctx ->
          send(test, :write_started)
          {:ok, "written"}
        end)

      tools = [blocking_tool("read_one", test), blocking_tool("read_two", test), write]

      calls = [
        call("c1", "read_one", %{"path" => "/1"}),
        call("c2", "read_two", %{"path" => "/2"}),
        call("c3", "write_one", %{"path" => "/out"})
      ]

      id = start_session(tools, [use_calls(calls), reply("done")])

      assert_receive {:started, "read_one", worker1, _args}, 2_000
      assert_receive {:started, "read_two", worker2, _args}, 2_000
      refute_receive :write_started, 50

      send(worker2, {:finish, "two"})
      refute_receive :write_started, 50

      send(worker1, {:finish, "one"})
      assert_receive :write_started, 2_000
      assert %{"completed" => true} = turn_end(id)

      results = of_kind(id, "tool_result")
      assert Enum.map(results, & &1["id"]) == ["c1", "c2", "c3"]
    end

    test "cancelling flushes buffered outcomes without deadlock" do
      test = self()

      tools = [
        blocking_tool("read_one", test),
        blocking_tool("read_two", test)
      ]

      calls = [
        call("c1", "read_one", %{"path" => "/one"}),
        call("c2", "read_two", %{"path" => "/two"})
      ]

      id = start_session(tools, [use_calls(calls), reply("never")])

      assert_receive {:started, "read_one", _worker1, _args}, 2_000
      assert_receive {:started, "read_two", worker2, _args}, 2_000

      send(worker2, {:finish, "two done"})

      eventually(fn ->
        state = :sys.get_state(Agent.whereis(id))
        Map.has_key?(state.turn.pending_outcomes, "c2")
      end)

      assert :ok = Agent.cancel(id)
      assert %{"reason" => "interrupted", "completed" => false} = turn_end(id)

      results = of_kind(id, "tool_result")
      assert Enum.map(results, & &1["id"]) == ["c1", "c2"]
      assert Enum.find(results, &(&1["id"] == "c2"))["status"] == "ok"
      assert Enum.find(results, &(&1["id"] == "c1"))["status"] == "may_have_had_effects"
    end

    test "a steering input interrupts an interruptible reader without deadlock" do
      test = self()
      reader = blocking_tool("read_one", test, interruptible: true)

      id =
        start_session(
          [reader],
          [use_calls([call("c1", "read_one", %{})]), reply("turned")]
        )

      assert_receive {:started, "read_one", _worker, _args}, 2_000
      {:ok, _input} = Agent.submit(id, "stop that", lane: "steering")

      assert %{"completed" => true} = turn_end(id)

      outcome = Enum.find(of_kind(id, "outcome"), &(&1["id"] == "c1"))
      assert outcome["ok"] == false
      assert outcome["content"] =~ "interrupted"
    end
  end

  describe "intent and prompt metadata" do
    test "intent is stripped before execution and journalled on started, outcome, and result" do
      test = self()

      read =
        tool("read_file", "read", "allow", fn args, _ctx ->
          send(test, {:ran, args})
          {:ok, "content"}
        end)

      id =
        start_session(
          [read],
          [
            use_calls([
              call("c1", "read_file", %{"path" => "a.txt", "i" => "check the file"})
            ]),
            reply("done")
          ]
        )

      assert_receive {:ran, %{"path" => "a.txt"} = args}, 2_000
      refute Map.has_key?(args, "i")
      assert %{"completed" => true} = turn_end(id)

      started = Enum.find(of_kind(id, "started"), &(&1["id"] == "c1"))
      assert started["intent"] == "check the file"

      outcome = Enum.find(of_kind(id, "outcome"), &(&1["id"] == "c1"))
      assert outcome["intent"] == "check the file"

      {:ok, transcript} = Agent.transcript(id)
      result = Enum.find(transcript, &(&1["kind"] == "tool_result"))
      assert result["intent"] == "check the file"
    end

    test "an invalid intent refuses the call before it runs" do
      test = self()

      read =
        tool("read_file", "read", "allow", fn args, _ctx ->
          send(test, {:ran, args})
          {:ok, "content"}
        end)

      id =
        start_session(
          [read],
          [
            use_calls([call("c1", "read_file", %{"path" => "a.txt", "i" => 42})]),
            reply("done")
          ]
        )

      assert %{"completed" => true} = turn_end(id)
      refute_received {:ran, _args}

      outcome = Enum.find(of_kind(id, "outcome"), &(&1["id"] == "c1"))
      assert outcome["ok"] == false
      assert outcome["content"] =~ "invalid intent"

      started = Enum.find(of_kind(id, "started"), &(&1["id"] == "c1"))
      refute Map.has_key?(started, "intent")
    end

    test "tool schemas gain the optional i field and prompt sections carry source ranges" do
      plain = %{
        "type" => "object",
        "properties" => %{"path" => %{"type" => "string"}},
        "required" => ["path"]
      }

      schema = Tools.intent_schema(plain)

      assert schema["properties"]["i"]["type"] == "string"
      assert schema["properties"]["path"] == %{"type" => "string"}
      assert schema["required"] == ["path"]
      refute Map.has_key?(plain["properties"], "i")

      rendered_tool = %{
        name: "read_file",
        description: "Read a file.",
        schema: plain
      }

      request = %{
        session_id: "agt-fence-test",
        turn: 1,
        messages: [%{role: "user", content: "hello"}],
        tools: [rendered_tool],
        mode: "execute",
        memory_snapshot: ""
      }

      rendered = Prompt.render(request)
      assert rendered =~ ~s("i")
      assert rendered =~ ~s("type":"string")

      sections = Prompt.sections(request)

      assert Enum.all?(sections, fn section ->
               is_binary(section.source) and
                 section.range == {section.offset, section.offset + section.length}
             end)

      tools_section = Enum.find(sections, &(&1.kind == :tools))
      assert tools_section.source == "tool_catalog"

      meta = Prompt.metadata(request)

      assert Enum.all?(meta.sections, fn section ->
               is_binary(section[:source]) and
                 match?({_, _}, section[:range])
             end)

      assert Enum.map(meta.source_ranges, & &1.source) == Enum.map(sections, & &1.source)
      assert Prompt.prefix_len(request) > 0
    end
  end

  describe "effect fence" do
    test "unknown outcome stores only a 24-hex digest and blocks identical replay while different args run" do
      test = self()
      args = %{"path" => "/notes.txt", "secret" => "raw-secret-token"}

      write =
        tool("write_file", "write", "allow", fn called, _ctx ->
          send(test, {:ran, called})
          {:ok, "wrote"}
        end)

      write_call = call("c1", "write_file", args)
      id = seed_session(unknown_records(write_call))

      script = [
        use_calls([call("c2", "write_file", args)]),
        use_calls([call("c3", "write_file", %{"path" => "/notes.txt", "secret" => "other"})]),
        reply("done")
      ]

      revive_session(id, [write], script)
      assert %{"completed" => true} = turn_end(id)

      refute_received {:ran, ^args}
      assert_received {:ran, %{"path" => "/notes.txt", "secret" => "other"}}

      fence = Enum.find(of_kind(id, "effect_fence"), & &1["digest"])
      assert fence["digest"] =~ ~r/\A[0-9a-f]{24}\z/
      refute Map.has_key?(fence, "args")
      refute Map.has_key?(fence, "name")
      refute inspect(fence) =~ "raw-secret-token"
      assert fence["digest"] == ToolPlanner.digest("write_file", args, %{workspace: "/"})

      blocked = Enum.find(of_kind(id, "outcome"), &(&1["id"] == "c2"))
      assert blocked["ok"] == false
      assert blocked["content"] =~ "effect fence"

      allowed = Enum.find(of_kind(id, "outcome"), &(&1["id"] == "c3"))
      assert allowed["ok"] == true

      assert status(id)["pending_fences"] == [fence["digest"]]
      assert {:ok, [digest]} = Agent.pending_fences(id)
      assert digest == fence["digest"]
    end

    test "approve_fence clears the pending digest and lets the identical call run" do
      test = self()
      args = %{"path" => "/approve.txt", "secret" => "token-to-approve"}

      write =
        tool("write_file", "write", "allow", fn called, _ctx ->
          send(test, {:ran, called})
          {:ok, "wrote"}
        end)

      id = seed_session(unknown_records(call("c1", "write_file", args)))

      script = [
        use_calls([call("c2", "write_file", args)]),
        reply("done"),
        use_calls([call("c3", "write_file", args)]),
        reply("done again")
      ]

      revive_session(id, [write], script)
      assert %{"completed" => true} = turn_end(id)
      refute_received {:ran, ^args}

      assert {:ok, [digest]} = Agent.pending_fences(id)
      assert {:error, :invalid_fence_digest} = Agent.approve_fence(id, "not-a-digest")
      assert :ok = Agent.approve_fence(id, digest, principal: "operator")
      assert {:ok, []} = Agent.pending_fences(id)
      assert status(id)["pending_fences"] == []

      clear = Enum.find(of_kind(id, "effect_fence_clear"), &(&1["digest"] == digest))
      assert clear["via"] == "approval"

      {:ok, _input} = Agent.submit(id, "again")
      assert_receive {:ran, ^args}, 2_000
      assert %{"completed" => true} = turn_end(id)
    end

    test "a successful readback on the same canonical path clears the fence" do
      test = self()
      write_args = %{"path" => "/dir/file.txt", "secret" => "token-to-readback"}

      write =
        tool("write_file", "write", "allow", fn called, _ctx ->
          send(test, {:ran, :write, called})
          {:ok, "wrote"}
        end)

      read =
        tool("read_file", "read", "allow", fn called, _ctx ->
          send(test, {:ran, :read, called})
          {:ok, "read back"}
        end)

      id =
        seed_session(
          unknown_records(call("c1", "write_file", write_args), ["write_file", "read_file"])
        )

      read_call = call("c2", "read_file", %{"path" => "/dir/sub/../file.txt"})
      write_call = call("c3", "write_file", write_args)

      script = [
        use_calls([read_call]),
        reply("done"),
        use_calls([write_call]),
        reply("done again")
      ]

      revive_session(id, [write, read], script)
      assert %{"completed" => true} = turn_end(id)

      assert_received {:ran, :read, %{"path" => "/dir/sub/../file.txt"}}
      assert status(id)["pending_fences"] == []

      clear = Enum.find(of_kind(id, "effect_fence_clear"), &(&1["via"] == "readback"))
      assert clear["digest"] =~ ~r/\A[0-9a-f]{24}\z/
      refute Map.has_key?(clear, "args")
      refute inspect(clear) =~ "token-to-readback"

      {:ok, _input} = Agent.submit(id, "again")
      assert_receive {:ran, :write, ^write_args}, 2_000
      assert %{"completed" => true} = turn_end(id)
    end

    test "EffectFence pending and resolved helpers track digest sequences" do
      digest = ToolPlanner.digest("write_file", %{"path" => "/x"}, %{workspace: "/"})

      fence = EffectFence.fence_entry("c1", digest)
      clear = EffectFence.clear_entry(digest, "approval", "c1")

      assert EffectFence.pending_digests([fence]) == [digest]
      assert EffectFence.pending_digest?(records_with_seq([clear, fence]), digest)
      refute EffectFence.pending_digest?(records_with_seq([fence, clear]), digest)

      assert EffectFence.resolved_for?(records_with_seq([fence, clear]), digest, "c1")
      refute EffectFence.resolved_for?(records_with_seq([fence]), digest, "c1")
    end
  end

  defp records_with_seq(records) do
    for {record, seq} <- Enum.with_index(records, 1) do
      record |> Map.put("seq", seq)
    end
  end
end
