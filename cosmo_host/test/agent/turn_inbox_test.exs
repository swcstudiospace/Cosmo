defmodule CosmoHost.Agent.TurnInboxTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Admission, Graph, Inbox, InputQueue, Journal, Scheduler}
  alias CosmoHost.Agent.Provider.Scripted

  defmodule Manual do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(request, reply_to, ref) do
      send(
        Application.fetch_env!(:cosmo_host, :turn_inbox_test_pid),
        {:asked, request, reply_to, ref}
      )

      :ok
    end
  end

  # The memory journal: while set, any append carrying a queued input row is
  # refused, so an inbox notice can be durable while its delivery is not.
  defmodule RefusingQueue do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal.Memory

    @impl true
    def append(id, entries) do
      if Application.get_env(:cosmo_host, :turn_inbox_refuse_queue) &&
           Enum.any?(entries, &(&1["kind"] == "queued")),
         do: {:error, :unavailable},
         else: Memory.append(id, entries)
    end

    @impl true
    defdelegate load(id), to: Memory
    @impl true
    defdelegate sessions(), to: Memory
    @impl true
    defdelegate search(query, limit), to: Memory
  end

  setup do
    put_env(:turn_inbox_test_pid, self())
    put_env(:turn_inbox_refuse_queue, false)
    :ok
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

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp use_tool(name, args \\ %{}) do
    {:ok,
     %{stop: "tool_use", text: nil, calls: [%{id: "c1", name: name, args: args}], usage: nil}}
  end

  defp wait_tool do
    test = self()

    %{
      name: "wait",
      class: "execute",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "wait",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _ctx ->
        send(test, {:waiting, self()})

        receive do
          :go -> {:ok, "went"}
        end
      end
    }
  end

  defp open(opts \\ []) do
    opts =
      Keyword.merge(
        [provider: Scripted, tools: [], journal: Journal.Memory, graph: Graph.Memory],
        opts
      )

    {:ok, id} = Agent.open_session(opts)
    :ok = Agent.subscribe(id)
    on_exit(fn -> stop_session(id) end)
    id
  end

  defp stop_session(id) do
    case Agent.whereis(id) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid, :normal)
    end
  catch
    :exit, _ -> :ok
  end

  defp seed(records, script, opts \\ []) do
    start_supervised!({Scripted, script})
    id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    stamped =
      for {record, seq} <- Enum.with_index(records, 1),
          do: Map.merge(record, %{"seq" => seq, "at" => "2026-01-01T00:00:00Z"})

    :ok = Journal.Memory.append(id, stamped)
    :ok = Agent.subscribe(id)

    opts =
      Keyword.merge(
        [provider: Scripted, journal: Journal.Memory, graph: Graph.Memory, tools: []],
        opts
      )

    {:ok, _pid} = Agent.revive(id, opts)
    on_exit(fn -> stop_session(id) end)
    id
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 2_000
    entry
  end

  defp entries(id, kind) do
    {:ok, transcript} = Agent.transcript(id)
    Enum.filter(transcript, &(&1["kind"] == kind))
  end

  defp records_of(id, kind) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == kind))
  end

  defp queued_ids(id) do
    {:ok, records} = Journal.Memory.load(id)
    records |> InputQueue.replay() |> Enum.map(& &1["id"])
  end

  defp eventually(check, tries \\ 300) do
    cond do
      found = check.() ->
        found

      tries == 0 ->
        flunk("condition never held")

      true ->
        receive do
        after
          10 -> eventually(check, tries - 1)
        end
    end
  end

  defp session_state(id), do: :sys.get_state(Agent.whereis(id))

  # ------------------------------------------------------------------
  # Versioned lossless queue

  test "versioned update, reorder, promote and withdraw reject stale versions" do
    id = open(provider: Manual)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:asked, _request, _reply_to, _ref}, 2_000
    {:ok, a} = Agent.submit(id, "a")
    {:ok, b} = Agent.submit(id, "b")
    {:ok, c} = Agent.submit(id, "c")

    eventually(fn -> queued_ids(id) == [a, b, c] end)

    assert {:ok,
            %{
              "id" => ^a,
              "version" => 2,
              "content" => "A",
              "effort" => "low",
              "meta" => %{"k" => 1}
            }} =
             Agent.update_input(id, a, 1, %{content: "A", effort: "low", meta: %{"k" => 1}})

    assert {:error, {:stale_version, 2}} = Agent.update_input(id, a, 1, %{content: "again"})
    assert {:error, :invalid_content} = Agent.update_input(id, a, 2, %{content: ""})
    assert {:error, :invalid_effort} = Agent.update_input(id, a, 2, %{effort: "huge"})
    assert {:error, :invalid_changes} = Agent.update_input(id, a, 2, %{unknown: true})

    assert {:ok, %{"id" => ^a, "version" => 3}} = Agent.reorder_input(id, a, 2, 2)
    assert queued_ids(id) == [b, c, a]

    assert {:ok, %{"id" => ^c, "version" => 2}} = Agent.promote_input(id, c, 1)
    assert queued_ids(id) == [c, b, a]

    assert {:error, {:stale_version, 3}} = Agent.withdraw_input(id, a, 2)
    assert {:ok, %{"id" => ^b, "version" => 2}} = Agent.withdraw_input(id, b, 1)
    assert {:error, :not_queued} = Agent.withdraw_input(id, b, 2)
    assert :ok = Agent.withdraw(id, c)
    assert queued_ids(id) == [a]

    {:ok, records} = Journal.Memory.load(id)

    assert [%{"version" => 1}, %{"version" => 1}, %{"version" => 1}] =
             Enum.filter(records, &(&1["kind"] == "queued" and &1["content"] != "go"))

    assert [%{"id" => ^a, "version" => 2}] =
             Enum.filter(records, &(&1["kind"] == "input_updated"))

    assert [%{"id" => ^a, "version" => 3, "position" => 2}] =
             Enum.filter(records, &(&1["kind"] == "input_reordered"))

    assert [%{"id" => ^c, "version" => 2, "position" => 0}] =
             Enum.filter(records, &(&1["kind"] == "input_promoted"))

    assert [%{"id" => ^b, "version" => 2}, %{"id" => ^c, "version" => 3}] =
             Enum.filter(records, &(&1["kind"] == "withdrawn"))

    assert :ok = Agent.cancel(id)
  end

  # ------------------------------------------------------------------
  # Explicit admission rules

  test "admission rules: steering now, follow-up at turn end, continuation only on empty ready set" do
    steer = %{"id" => "s", "lane" => "steering"}
    follow = %{"id" => "f", "lane" => "follow_up"}
    cont = %{"id" => "c", "lane" => "continuation"}

    assert Admission.opening([steer, follow, cont], false) == [steer]
    assert Admission.opening([follow, cont], false) == [follow]
    assert Admission.opening([cont], false) == [cont]
    assert Admission.opening([steer, follow], true) == [steer]

    assert Admission.admit_during_turn?(steer, 3, [steer, follow, cont])
    refute Admission.admit_during_turn?(follow, 3, [follow])
    refute Admission.admit_during_turn?(cont, 3, [cont])
    refute Admission.admit_during_turn?(cont, 0, [cont, follow])
    assert Admission.admit_during_turn?(cont, 0, [cont])

    id = open(provider: Manual)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:asked, _request, _reply_to, _ref}, 2_000
    {:ok, steer_id} = Agent.submit(id, "steer", lane: "steering")
    {:ok, follow_id} = Agent.submit(id, "follow")
    {:ok, cont_id} = Agent.submit(id, "continue", lane: "continuation")

    eventually(fn -> MapSet.member?(session_state(id).turn.sent, steer_id) end)

    sent = session_state(id).turn.sent
    assert MapSet.member?(sent, steer_id)
    refute MapSet.member?(sent, follow_id)
    refute MapSet.member?(sent, cont_id)

    assert :ok = Agent.cancel(id)
  end

  # ------------------------------------------------------------------
  # Lossless cancel requeue

  test "cancel requeues unadmitted inputs at the front preserving ids and versions" do
    start_supervised!({Scripted, [use_tool("wait"), reply("never")]})
    id = open(tools: [wait_tool()])

    {:ok, _go} = Agent.submit(id, "go")
    assert_receive {:waiting, worker}, 2_000
    {:ok, first} = Agent.submit(id, "first")
    {:ok, second} = Agent.submit(id, "second")
    {:ok, steer} = Agent.submit(id, "steer", lane: "steering")

    eventually(fn ->
      state = session_state(id)

      state.turn != nil and MapSet.member?(state.turn.sent, steer) and
        Enum.map(state.queue, & &1["id"]) == [first, second, steer]
    end)

    assert :ok = Agent.cancel(id)
    assert %{"reason" => "interrupted"} = turn_end(id)
    send(worker, :go)

    {:ok, records} = Journal.Memory.load(id)

    assert [%{"entries" => entries}] =
             Enum.filter(records, &(&1["kind"] == "requeued"))

    assert Enum.map(entries, & &1["id"]) == [steer, first, second]
    assert Enum.map(entries, & &1["version"]) == [1, 1, 1]

    :ok = GenServer.stop(Agent.whereis(id))
  end

  test "a requeued order replays across a restart with ids and versions preserved" do
    records = [
      session_record(),
      queued_record("in-first", "first"),
      queued_record("in-second", "second"),
      queued_record("in-steer", "steer", "steering"),
      %{"kind" => "cancel", "turn" => 1},
      %{
        "kind" => "requeued",
        "turn" => 1,
        "entries" => [
          %{"id" => "in-steer", "version" => 1},
          %{"id" => "in-first", "version" => 1},
          %{"id" => "in-second", "version" => 1}
        ]
      },
      %{"kind" => "halted", "turn" => 1}
    ]

    id = seed(records, [])

    eventually(fn ->
      Enum.map(session_state(id).queue, & &1["id"]) == ["in-steer", "in-first", "in-second"]
    end)

    state = session_state(id)
    assert Enum.map(state.queue, & &1["version"]) == [1, 1, 1]
    :ok = GenServer.stop(Agent.whereis(id))
  end

  # ------------------------------------------------------------------
  # Durable coalesced inbox

  test "a single notice delivers inline and is acked only with a durable input row" do
    start_supervised!({Scripted, [reply("noted")]})
    id = open(journal: RefusingQueue, inbox_threshold: 3)

    assert {:ok, %{"input_ids" => [input_id]}} =
             Agent.inbox_notice(id, %{"type" => "job", "content" => "one notice", "key" => "k-1"})

    assert is_binary(input_id)
    assert %{"completed" => true} = turn_end(id)
    assert Agent.inbox(id) == {:ok, []}

    assert [%{"content" => "one notice", "key" => "k-1", "version" => 1}] =
             records_of(id, "queued")

    assert [%{"type" => "job", "id" => notice_id}] = records_of(id, "inbox")
    assert [%{"ids" => [^notice_id]}] = records_of(id, "inbox_ack")

    queued = hd(records_of(id, "queued"))
    ack = hd(records_of(id, "inbox_ack"))
    assert queued["seq"] < ack["seq"]
  end

  test "pending notices above the threshold coalesce into one continuation row" do
    id =
      open(
        provider: Manual,
        journal: RefusingQueue,
        inbox_threshold: 2
      )

    put_env(:turn_inbox_refuse_queue, true)

    for n <- 1..3 do
      assert {:error, :journal_unavailable} =
               Agent.inbox_notice(id, %{
                 "type" => "job",
                 "content" => "notice #{n}",
                 "key" => "k-#{n}"
               })
    end

    assert length(records_of(id, "inbox")) == 3
    assert records_of(id, "queued") == []
    assert records_of(id, "inbox_ack") == []
    assert {:ok, %{"state" => "idle", "queued" => 0, "inbox_pending" => 3}} = Agent.status(id)
    assert {:ok, pending} = Agent.inbox(id)
    assert length(pending) == 3

    put_env(:turn_inbox_refuse_queue, false)
    assert {:ok, %{"input_ids" => [coalesced]}} = Agent.inbox_flush(id)
    assert is_binary(coalesced)

    assert [%{"coalesced" => true, "content" => content, "notices" => notice_ids}] =
             records_of(id, "queued")

    assert length(notice_ids) == 3
    assert content =~ "Pending notices (3)"
    assert content =~ "notice 1"
    assert content =~ "notice 2"
    assert content =~ "notice 3"

    assert [%{"ids" => acked}] = records_of(id, "inbox_ack")
    assert Enum.sort(acked) == Enum.sort(notice_ids)
    assert Agent.inbox(id) == {:ok, []}

    assert_receive {:asked, _request, _reply_to, _ref}, 2_000
    assert :ok = Agent.cancel(id)
  end

  test "pending notices replay across a restart and deliver once" do
    start_supervised!({Scripted, [reply("replayed")]})
    id = open(journal: RefusingQueue, inbox_threshold: 4)
    put_env(:turn_inbox_refuse_queue, true)

    for n <- 1..2 do
      assert {:error, :journal_unavailable} =
               Agent.inbox_notice(id, %{"type" => "scheduler", "content" => "replay #{n}"})
    end

    assert {:ok, %{"inbox_pending" => 2, "queued" => 0}} = Agent.status(id)
    :ok = GenServer.stop(Agent.whereis(id))

    # The stopped session is read from its journal, not revived.
    assert {:ok, %{"inbox_pending" => 2, "queued" => 0}} = Agent.status(id)
    assert {:ok, pending} = Agent.inbox(id)
    assert Enum.map(pending, & &1["content"]) == ["replay 1", "replay 2"]

    put_env(:turn_inbox_refuse_queue, false)

    {:ok, _pid} =
      Agent.revive(id, provider: Scripted, journal: RefusingQueue, graph: Graph.Memory, tools: [])

    assert %{"completed" => true} = turn_end(id)

    assert [%{"content" => "replay 1"}, %{"content" => "replay 2"}] =
             records_of(id, "queued")

    assert Agent.inbox(id) == {:ok, []}
    {:ok, inputs} = Agent.transcript(id)
    contents = for %{"kind" => "input"} = input <- inputs, do: input["content"]
    assert "replay 1" in contents
    assert "replay 2" in contents
  end

  test "job end and scheduler prompts deliver through the inbox" do
    put_env(:agent_schedule_min_ms, 10)
    start_supervised!({Scripted, [reply("job noted"), reply("schedule noted")]})
    id = open()

    :ok = Agent.job_started(id, "job-1", "sleep 1")
    :ok = Agent.job_ended(id, "job-1", "job output ready")
    assert %{"completed" => true} = turn_end(id)

    assert [%{"type" => "job", "job_id" => "job-1"}] = records_of(id, "inbox")
    assert [%{"content" => "job output ready"}] = records_of(id, "queued")
    assert Agent.inbox(id) == {:ok, []}

    {:ok, %{"id" => schedule}} =
      Scheduler.add(id, {:at, DateTime.utc_now()}, "wake via scheduler")

    on_exit(fn -> Scheduler.remove(schedule) end)
    assert %{"completed" => true} = turn_end(id)

    assert Enum.any?(records_of(id, "inbox"), &(&1["type"] == "scheduler"))
    assert Enum.any?(records_of(id, "queued"), &(&1["content"] == "wake via scheduler"))
  end

  test "a child completion becomes a durable subagent notice for its parent" do
    id = open(provider: Manual)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:asked, _parent_request, parent_reply_to, parent_ref}, 2_000

    {:ok, child} =
      Agent.open_session(
        provider: Manual,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory,
        kind: "child",
        depth: 1,
        parent: id
      )

    {:ok, _} = Agent.submit(child, "task")
    assert_receive {:asked, _child_request, child_reply_to, child_ref}, 2_000
    send(child_reply_to, {:agent_model, child_ref, reply("child done")})

    eventually(fn ->
      Enum.any?(records_of(id, "queued"), &(&1["content"] =~ "Subagent #{child}"))
    end)

    assert Enum.any?(
             records_of(id, "inbox"),
             &(&1["type"] == "subagent" and &1["child_id"] == child)
           )

    # The parent's final reply admits the queued continuation (the child notice).
    send(parent_reply_to, {:agent_model, parent_ref, reply("parent draft")})
    assert_receive {:asked, next_request, next_reply_to, next_ref}, 2_000
    assert last_message(next_request) =~ "Subagent #{child}"

    send(next_reply_to, {:agent_model, next_ref, reply("parent final")})
    assert %{"completed" => true} = turn_end(id)
  end

  defp last_message(request) do
    message = List.last(request.messages)
    message.content
  end

  # ------------------------------------------------------------------
  # Stop gates

  test "an owed background job turns the first final reply into interim text and nudges once" do
    start_supervised!({Scripted, [reply("first draft"), reply("final answer")]})
    id = open()

    :ok = Agent.job_started(id, "job-owed", "sleep 30")
    {:ok, _} = Agent.submit(id, "go")

    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)
    assert length(Scripted.requests()) == 2

    texts = for %{"text" => text} <- entries(id, "assistant"), do: text
    assert texts == ["first draft", "final answer"]

    assert Enum.any?(
             List.last(Scripted.requests()).messages,
             &(to_string(&1.content) =~ "Background work is still owed")
           )
  end

  test "an unsettled subagent receipt nudges the stop gate" do
    records = [
      session_record(),
      %{
        "kind" => "queued",
        "turn" => 0,
        "id" => "in-1",
        "lane" => "follow_up",
        "source" => "operator",
        "content" => "go",
        "version" => 1
      },
      %{
        "kind" => "delegation_receipt",
        "turn" => 0,
        "child_id" => "agt-child-1",
        "parent_id" => "agt-parent",
        "work_order" => "work",
        "title" => "delegated",
        "continues" => nil,
        "status" => "started",
        "outcome" => nil
      }
    ]

    id = seed(records, [reply("draft"), reply("final after subagent")])

    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)
    assert length(Scripted.requests()) == 2

    assert Enum.any?(
             List.last(Scripted.requests()).messages,
             &(to_string(&1.content) =~ "Subagent work is still owed")
           )
  end

  test "stop nudges are bounded by the configured limit and keep the last reply" do
    records = [
      session_record(),
      %{
        "kind" => "queued",
        "turn" => 0,
        "id" => "in-1",
        "lane" => "follow_up",
        "source" => "operator",
        "content" => "go",
        "version" => 1
      },
      %{"kind" => "job_start", "turn" => 0, "id" => "job-1", "command" => "sleep 30"},
      %{
        "kind" => "delegation_receipt",
        "turn" => 0,
        "child_id" => "agt-child-1",
        "parent_id" => "agt-parent",
        "work_order" => "work",
        "title" => "delegated",
        "continues" => nil,
        "status" => "started",
        "outcome" => nil
      }
    ]

    id =
      seed(records, [reply("candidate one"), reply("candidate two"), reply("never")],
        max_stop_nudges: 1
      )

    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)
    assert length(Scripted.requests()) == 2

    texts = for %{"text" => text} <- entries(id, "assistant"), do: text
    assert texts == ["candidate one", "candidate two"]
  end

  test "without a model call left the candidate text is kept as the final answer" do
    start_supervised!({Scripted, [reply("kept candidate")]})
    id = open(max_model_calls: 1)

    :ok = Agent.job_started(id, "job-owed", "sleep 30")
    {:ok, _} = Agent.submit(id, "go")

    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)
    assert length(Scripted.requests()) == 1

    texts = for %{"text" => text} <- entries(id, "assistant"), do: text
    assert texts == ["kept candidate"]
  end

  # ------------------------------------------------------------------
  # Inbox pure API

  test "inbox pending and coalesce are derived from journal records" do
    n1 = Inbox.new(%{"type" => "job", "content" => "one"})
    n2 = Inbox.new(%{"type" => "subagent", "content" => "two"})
    records = [n1, n2, hd(Inbox.ack_entries([n1["id"]]))]

    assert [%{"content" => "two"}] = Inbox.pending(records)
    assert Inbox.count(records) == 1
    assert {:coalesced, [_, _]} = Inbox.delivery([n1, n2], 1)
    assert {:inline, [_, _]} = Inbox.delivery([n1, n2], 2)
    assert Inbox.coalesce([n1, n2]) =~ "Pending notices (2)"
  end

  defp queued_record(id, content, lane \\ "follow_up") do
    %{
      "kind" => "queued",
      "turn" => 0,
      "id" => id,
      "lane" => lane,
      "source" => "operator",
      "content" => content,
      "version" => 1
    }
  end

  defp session_record do
    %{
      "kind" => "session",
      "turn" => 0,
      "title" => "t",
      "owner" => "operator",
      "kind_of" => "primary",
      "depth" => 0,
      "parent" => nil,
      "tools" => []
    }
  end
end
