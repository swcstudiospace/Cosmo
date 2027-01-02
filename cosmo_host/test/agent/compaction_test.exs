defmodule CosmoHost.Agent.CompactionTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Compaction, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  # As the Muse provider does: the request runs in a task of its own. It answers
  # by purpose, so another test's session cannot take its replies.
  defmodule Started do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(request, reply_to, ref) do
      text =
        if request[:purpose] == :summary, do: "SUMMARY", else: String.duplicate("x", 300)

      send(
        reply_to,
        {:agent_model, ref, {:ok, %{stop: "end", text: text, calls: [], usage: nil}}}
      )

      {:started, spawn(fn -> :ok end)}
    end
  end

  # A provider whose prompt has 25_000 bytes for the transcript.
  defmodule Budgeted do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(request, reply_to, ref),
      do: CosmoHost.Agent.Provider.Scripted.request(request, reply_to, ref)

    @impl true
    def transcript_budget(_request), do: 25_000
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 2_000
    entry
  end

  test "a long transcript is summarised and later requests carry the summary" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 340)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    long = String.duplicate("x", 300)
    start_supervised!({Scripted, [reply(long), reply("SUMMARY"), reply("ok")]})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)
    # The second call is handled after the summary reply already in the mailbox.
    {:ok, _} = Agent.status(id)
    {:ok, %{"usage" => usage}} = Agent.status(id)
    # The summary is the session's spend, not the turn's.
    assert usage["session"]["output"] > usage["turn"]["output"]

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))

    {:ok, _} = Agent.submit(id, "more")
    turn_end(id)

    assert [_, _, next] = Scripted.requests()
    contents = Enum.map(next.messages, & &1.content)
    assert [summary, "go", "more"] = contents
    assert summary =~ "SUMMARY"
  end

  test "a provider that runs requests in its own task is summarised" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 200)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    {:ok, id} =
      Agent.open_session(
        provider: Started,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)
    {:ok, _} = Agent.status(id)
    {:ok, _} = Agent.status(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))
  end

  test "a summary request keeps its whole source, and the summary is never dropped" do
    render = fn messages, extra ->
      %{session_id: "s", turn: 1, messages: messages, tools: [], nudge: false}
      |> Map.merge(extra)
      |> CosmoHost.Agent.Provider.Prompt.render()
    end

    source = String.duplicate("a", 30_000) <> " END-OF-SOURCE"
    assert render.([%{role: "user", content: source}], %{purpose: :summary}) =~ "END-OF-SOURCE"

    [summary] =
      Compaction.messages([
        %{"kind" => "summary", "seq" => 1, "text" => "KEEP-ME", "through" => 0, "input" => nil}
      ])

    big = %{role: "assistant", content: String.duplicate("b", 20_000), calls: []}
    later = [big, big, big, big, %{role: "user", content: "now"}]
    assert render.([summary | later], %{}) =~ "KEEP-ME"
  end

  defp asks(seq, turn, ids) do
    calls = Enum.map(ids, &%{"id" => &1, "name" => "read", "args" => %{}})
    %{"kind" => "assistant", "seq" => seq, "turn" => turn, "text" => "", "calls" => calls}
  end

  defp answers(seq, turn, id) do
    %{
      "kind" => "tool_result",
      "seq" => seq,
      "turn" => turn,
      "id" => id,
      "name" => "read",
      "status" => "ok",
      "content" => String.duplicate("r", 200)
    }
  end

  # Every result follows the message that made its call, and the other way round.
  defp paired?(messages) do
    called = for %{calls: calls} <- messages, call <- calls, do: call.id
    answered = for %{role: "tool", call_id: id} <- messages, do: id
    Enum.sort(called) == Enum.sort(answered)
  end

  test "a cut never splits a call from its result" do
    # The next turn's input was journalled before the last result of `c2`.
    records = [
      %{"kind" => "input", "seq" => 1, "turn" => 1, "content" => String.duplicate("a", 500)},
      asks(2, 1, ["c1"]),
      answers(3, 1, "c1"),
      asks(4, 1, ["c2", "c3"]),
      answers(5, 1, "c2"),
      %{"kind" => "input", "seq" => 6, "turn" => 2, "content" => "latest"},
      answers(7, 2, "c3")
    ]

    assert %{through: 3} = plan = Compaction.plan(records, 900)
    summary = plan |> Compaction.record("S") |> Map.put("seq", 8)
    assert paired?(Compaction.messages(records ++ [summary]))
  end

  test "what was sent stays the start of what is sent next" do
    records = [
      %{"kind" => "input", "seq" => 1, "turn" => 1, "content" => "a"},
      %{"kind" => "summary", "seq" => 2, "text" => "S", "through" => 1, "input" => "a"},
      asks(3, 1, ["c1"]),
      answers(4, 1, "c1"),
      %{"kind" => "turn_end", "seq" => 5, "turn" => 1},
      %{"kind" => "input", "seq" => 6, "turn" => 2, "content" => "b"}
    ]

    sent = for n <- 2..6, do: records |> Enum.take(n) |> Compaction.messages()

    for [before, later] <- Enum.chunk_every(sent, 2, 1, :discard) do
      assert List.starts_with?(later, before)
    end
  end

  test "the prompt ceiling keeps a call with its results or omits both" do
    render = fn messages ->
      CosmoHost.Agent.Provider.Prompt.render(%{
        session_id: "s",
        turn: 1,
        messages: messages,
        tools: [],
        nudge: false
      })
    end

    round = fn n, size ->
      ids = ["r#{n}a", "r#{n}b", "r#{n}c"]
      calls = Enum.map(ids, &%{id: &1, name: "read", args: %{}})

      [%{role: "assistant", content: "round-#{n}", calls: calls}] ++
        for id <- ids do
          %{
            role: "tool",
            content: "out-#{id} " <> String.duplicate("o", size),
            call_id: id,
            name: "read",
            ok: true
          }
        end
    end

    ask = [%{role: "user", content: "go"}]

    # The second-oldest round's last results alone would still fit.
    prompt = render.(ask ++ Enum.flat_map(1..6, &round.(&1, 6_000)))
    assert byte_size(prompt) <= CosmoHost.Agent.Provider.Prompt.max_bytes()
    assert prompt =~ "omitted"

    for n <- 1..6 do
      shown = prompt =~ "round-#{n}"
      for id <- ~w(a b c), do: assert(prompt =~ "out-r#{n}#{id} " == shown)
    end

    # The newest round is larger than the prompt: all of it is shown, cut down.
    prompt = render.(ask ++ round.(1, 60_000))
    assert byte_size(prompt) <= CosmoHost.Agent.Provider.Prompt.max_bytes()
    assert prompt =~ "round-1"
    for id <- ~w(a b c), do: assert(prompt =~ "out-r1#{id} ")
  end

  test "the prompt stays under its ceiling when the pinned entries or many results overfill it" do
    render = fn messages ->
      CosmoHost.Agent.Provider.Prompt.render(%{
        session_id: "s",
        turn: 1,
        messages: messages,
        tools: [],
        nudge: false
      })
    end

    round = fn count, size ->
      ids = Enum.map(1..count, &"r#{&1}")
      calls = Enum.map(ids, &%{id: &1, name: "read", args: %{}})

      [%{role: "assistant", content: "round", calls: calls}] ++
        for id <- ids do
          content = "out-#{id} " <> String.duplicate("o", size)
          %{role: "tool", content: content, call_id: id, name: "read", ok: true}
        end
    end

    large = String.duplicate("u", 60_000)

    head = [
      %{role: "user", content: String.duplicate("s", 8_000), summary: true},
      %{role: "user", content: large, summary: true, pinned: true}
    ]

    prompt = render.(head ++ round.(3, 60_000) ++ [%{role: "user", content: large}])
    assert byte_size(prompt) <= CosmoHost.Agent.Provider.Prompt.max_bytes()
    for n <- 1..3, do: assert(prompt =~ "out-r#{n} ")

    # More results than the room holds truncation notes for.
    prompt = render.([%{role: "user", content: "go"}] ++ round.(3_000, 100))
    assert byte_size(prompt) <= CosmoHost.Agent.Provider.Prompt.max_bytes()
    assert prompt =~ "omitted"
  end

  test "a turn that still fits stays verbatim after the cut" do
    records = [
      %{"kind" => "input", "seq" => 1, "turn" => 1, "content" => String.duplicate("a", 500)},
      %{"kind" => "assistant", "seq" => 2, "turn" => 1, "text" => "done", "calls" => []},
      %{"kind" => "input", "seq" => 3, "turn" => 2, "content" => "latest"},
      %{"kind" => "assistant", "seq" => 4, "turn" => 2, "text" => "reply", "calls" => []}
    ]

    assert %{through: 2, input: nil} = plan = Compaction.plan(records, 400)

    summary = plan |> Compaction.record("S") |> Map.put("seq", 5)

    assert [%{content: head}, %{content: "latest"}, %{content: "reply"}] =
             Compaction.messages(records ++ [summary])

    assert head =~ "S"
  end

  test "many small messages count with their framing, so they are summarised" do
    rounds =
      Enum.flat_map(1..60, &[asks(&1 * 2, 1, ["c#{&1}"]), answers(&1 * 2 + 1, 1, "c#{&1}")])

    records = [input(1, 1, "go", "operator") | rounds]
    limit = 14_000

    assert Compaction.size(Compaction.messages(records)) < limit
    assert %{through: through} = Compaction.plan(records, limit)
    assert through > 1
  end

  test "compacts before the prompt would drop messages" do
    long = String.duplicate("x", 30_000)
    start_supervised!({Scripted, [reply(long), reply("SUMMARY")]})

    {:ok, id} =
      Agent.open_session(
        provider: Budgeted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)

    # Compaction runs beside the turn, so its summary may land after the
    # turn_end broadcast: wait for it instead of counting status calls.
    assert %{"text" => "SUMMARY"} = summary_of(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))

    alias CosmoHost.Agent.Provider.Prompt
    budget = Prompt.transcript_budget(%{tools: [], mode: "execute"})
    piece = %{role: "assistant", content: String.duplicate("y", div(budget, 8)), calls: []}
    messages = List.duplicate(piece, 6)
    refute Prompt.render(%{messages: messages, tools: [], mode: "execute"}) =~ "omitted ..."
  end

  defp marked(seq, id), do: Map.put(answers(seq, 1, id), "content", "mark-#{id} " <> filler())
  defp filler, do: String.duplicate("r", 2_000)

  defp input(seq, turn, content, source) do
    %{"kind" => "input", "seq" => seq, "turn" => turn, "content" => content, "source" => source}
  end

  defp held(plan, records) do
    for %{"kind" => "tool_result", "seq" => seq, "id" => id} <- records, seq <= plan.through do
      assert plan.prompt =~ "mark-#{id} "
      id
    end
  end

  test "a summary never covers more than its prompt held" do
    rounds = Enum.flat_map(1..45, &[asks(&1 * 2, 1, ["c#{&1}"]), marked(&1 * 2 + 1, "c#{&1}")])
    records = [input(1, 1, "go", "operator") | rounds]

    plan = Compaction.plan(records, 10_000)

    assert plan.through < List.last(records)["seq"]
    assert [_ | _] = held(plan, records)
    assert byte_size(plan.prompt) < 31_000
    assert plan.input == "go"
  end

  test "one reply too large for a summary is cut to shares and still advances" do
    ids = Enum.map(1..40, &"c#{&1}")
    results = for {id, n} <- Enum.with_index(ids, 3), do: marked(n, id)
    records = [asks(2, 1, ids) | results]

    plan = Compaction.plan(records, 10_000)

    assert plan.through == 42
    assert length(held(plan, records)) == 40
    assert byte_size(plan.prompt) < 31_000
  end

  test "a history too long for one request is summarised in turn" do
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)
    script = List.duplicate(reply("ok"), 17) ++ [reply("FIRST"), reply("SECOND")]
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)

    for _ <- 1..16 do
      {:ok, _} = Agent.submit(id, filler())
      turn_end(id)
    end

    # The last turn's end handling is over before the threshold drops.
    {:ok, _} = Agent.status(id)
    Application.put_env(:cosmo_host, :agent_compact_bytes, 1_000)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)

    # Each summary starts the next compaction beside the turn: wait until the
    # chain has journalled both before reading the journal.
    summaries =
      eventually(fn ->
        {:ok, records} = Journal.Memory.load(id)

        case Enum.filter(records, &(&1["kind"] == "summary")) do
          [_, _ | _] = found -> found
          _ -> nil
        end
      end)

    assert [%{"text" => "FIRST", "through" => first}, %{"text" => "SECOND", "through" => second}] =
             summaries

    assert second > first
  end

  test "a runtime nudge does not unpin what the operator asked" do
    rounds =
      Enum.flat_map(1..12, fn n ->
        [
          asks(n * 2, 1, ["c#{n}"]),
          Map.put(answers(n * 2 + 1, 1, "c#{n}"), "content", String.duplicate("r", 8_000))
        ]
      end)

    records =
      [input(1, 1, "DEPLOY-TO-STAGING", "operator") | rounds] ++
        [input(30, 2, "keep working on the goal", "runtime")]

    prompt =
      CosmoHost.Agent.Provider.Prompt.render(%{messages: Compaction.messages(records), tools: []})

    assert prompt =~ "omitted"
    assert prompt =~ "DEPLOY-TO-STAGING"

    assert %{input: "DEPLOY-TO-STAGING"} = Compaction.plan(records, 10_000)
  end

  test "prune replaces old tool results deterministically and keeps calls paired with the latest turn" do
    old = String.duplicate("o", 500)
    latest = String.duplicate("n", 500)

    records = [
      input(1, 1, "go", "operator"),
      asks(2, 1, ["c1"]),
      Map.put(answers(3, 1, "c1"), "content", old),
      asks(4, 1, ["c2"]),
      Map.put(answers(5, 1, "c2"), "content", String.duplicate("p", 500)),
      input(6, 2, "more", "operator"),
      asks(7, 2, ["c3"]),
      Map.put(answers(8, 2, "c3"), "content", latest)
    ]

    pruned = Compaction.prune(records)
    assert pruned == Compaction.shake(records)
    assert Compaction.prune(pruned) == pruned
    assert Enum.map(pruned, & &1["seq"]) == Enum.map(records, & &1["seq"])
    assert paired?(Compaction.messages(pruned))

    old_result = Enum.find(pruned, &(&1["kind"] == "tool_result" and &1["id"] == "c1"))
    assert old_result["content"] == "[pruned tool result: read (ok), 500 bytes]"
    assert old_result["pruned"] == true

    latest_result = Enum.find(pruned, &(&1["kind"] == "tool_result" and &1["id"] == "c3"))
    assert latest_result["content"] == latest
    refute latest_result["pruned"]
  end

  test "a summary source uses pruned old tool results and keeps the latest turn" do
    old = String.duplicate("o", 3_000)

    records = [
      input(1, 1, "go", "operator"),
      asks(2, 1, ["c1"]),
      Map.put(answers(3, 1, "c1"), "content", old),
      input(4, 2, "later", "operator"),
      asks(5, 2, ["c2"]),
      Map.put(answers(6, 2, "c2"), "content", String.duplicate("n", 3_000))
    ]

    plan = Compaction.plan(records, 1_000)
    assert plan
    assert plan.prompt =~ "[pruned tool result: read (ok), 3000 bytes]"
    refute plan.prompt =~ old
    assert plan.input == "later"
  end

  test "compaction arms cover threshold, overflow, empty reply, refusal and requested" do
    assert Compaction.arms() == [:threshold, :overflow, :empty_reply, :refusal, :requested]
    assert Compaction.arm(:threshold) == :threshold
    assert Compaction.arm(:requested) == :requested
    assert Compaction.arm({:error, {:context_overflow, "too long"}}) == :overflow
    assert Compaction.arm(:context_overflow) == :overflow
    assert Compaction.arm({:error, :overflow}) == :overflow
    assert Compaction.arm({:error, :no_reply_text}) == :empty_reply
    assert Compaction.arm(%{stop: "end", text: "", calls: []}) == :empty_reply
    assert Compaction.arm(%{stop: "refusal", text: "no", calls: []}) == :refusal
    assert Compaction.arm(%{stop: "end", text: "done", calls: []}) == nil
    assert Compaction.arm({:error, :boom}) == nil
    assert Compaction.failure_arm({:capacity, "busy"}) == nil
  end

  test "the effective limit is anchored by provider budget, context window and per-model usage" do
    assert Compaction.limit(threshold: 1_234, records: []) == 1_234
    assert Compaction.limit(provider: Budgeted, threshold: 40_000, records: []) == 18_750

    usage_a = %{
      "kind" => "usage",
      "seq" => 1,
      "turn" => 1,
      "input" => 100,
      "output" => 10,
      "bytes" => 400,
      "model" => "model-a",
      "provider" => "muse"
    }

    usage_b = %{
      "kind" => "usage",
      "seq" => 2,
      "turn" => 1,
      "input" => 400,
      "output" => 10,
      "bytes" => 800,
      "model" => "model-b",
      "provider" => "muse"
    }

    records = [usage_a, usage_b]

    assert Compaction.limit(
             records: records,
             threshold: 40_000,
             context_window: 1_000,
             model: "model-a"
           ) == 3_000

    assert Compaction.limit(
             records: records,
             threshold: 40_000,
             context_window: 1_000,
             model: "model-b"
           ) == 1_500

    weird = %{"kind" => "usage", "input" => 1, "bytes" => 10_000, "model" => "model-a"}

    assert Compaction.limit(
             records: [weird],
             threshold: 40_000,
             context_window: 1_000,
             model: "model-a"
           ) == 3_000

    summary_usage = %{
      "kind" => "usage",
      "off_turn" => true,
      "input" => 50,
      "bytes" => 10_000,
      "model" => "model-a"
    }

    assert Compaction.limit(
             records: [usage_a, summary_usage],
             threshold: 40_000,
             context_window: 1_000,
             model: "model-a"
           ) == 3_000

    assert Compaction.limit(records: [usage_a], threshold: 1_234, model: "model-a") == 1_234
  end

  test "a deterministic digest summary covers the plan's source" do
    records = [input(1, 1, "go", "operator"), asks(2, 1, ["c1"]), answers(3, 1, "c1")]

    plan = Compaction.plan(records, 100)
    assert plan

    first = Compaction.fallback(plan, records)
    assert first == Compaction.fallback(plan, records)
    assert first["kind"] == "summary"
    assert first["through"] == plan.through
    assert first["input"] == plan.input
    assert first["text"] =~ "Deterministic digest"
    assert byte_size(first["text"]) <= 8_000
  end

  defp eventually(check, tries \\ 200) do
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

  defp summary_of(id) do
    eventually(fn ->
      {:ok, records} = Journal.Memory.load(id)
      Enum.find(records, &(&1["kind"] == "summary"))
    end)
  end

  defp session_with(script) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    id
  end

  test "a failed summary request stores a deterministic digest instead of dropping it" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 340)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    long = String.duplicate("x", 300)
    id = session_with([reply(long), {:error, :boom}, reply("ok")])

    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)

    digest = summary_of(id)
    assert digest["text"] =~ "Deterministic digest"
    assert digest["through"] >= 1

    {:ok, _} = Agent.submit(id, "more")
    turn_end(id)

    assert [_, _, next] = Scripted.requests()
    assert hd(next.messages).content =~ "Deterministic digest"
  end

  test "a summary request that times out falls back to a digest" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 340)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    long = String.duplicate("x", 300)
    id = session_with([reply(long), :hang])
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)

    pid = Agent.whereis(id)

    compaction =
      eventually(fn ->
        case :sys.get_state(pid) do
          %{compaction: %{ref: ref} = compaction} when is_reference(ref) -> compaction
          _other -> nil
        end
      end)

    send(pid, {:compaction_timeout, compaction.ref})

    digest = summary_of(id)
    assert digest["text"] =~ "Deterministic digest"
    assert digest["through"] >= 1
  end

  test "an overflow failure compacts and retries the turn" do
    id =
      session_with([{:error, {:context_overflow, "too long"}}, reply("SUMMARY"), reply("done")])

    {:ok, _} = Agent.submit(id, "go")
    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))

    assert [first, summary_req, retry] = Scripted.requests()
    assert Map.get(first, :purpose) != :summary
    assert Map.get(summary_req, :purpose) == :summary
    assert Map.get(retry, :purpose) != :summary
    assert hd(retry.messages).content =~ "SUMMARY"
  end

  test "an empty reply compacts and retries the turn" do
    empty = {:ok, %{stop: "end", text: "", calls: [], usage: nil}}
    id = session_with([empty, reply("SUMMARY"), reply("done")])

    {:ok, _} = Agent.submit(id, "go")
    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))
    assert hd(List.last(Scripted.requests()).messages).content =~ "SUMMARY"
    assert length(Scripted.requests()) == 3
  end

  test "a refusal reply compacts and retries the turn" do
    refusal = {:ok, %{stop: "refusal", text: "I cannot help with that", calls: [], usage: nil}}
    id = session_with([refusal, reply("SUMMARY"), reply("done")])

    {:ok, _} = Agent.submit(id, "go")
    assert %{"completed" => true, "reason" => "text_response"} = turn_end(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))
    refute Enum.any?(records, &(&1["kind"] == "assistant" and &1["text"] =~ "I cannot help"))
    assert length(Scripted.requests()) == 3
  end

  test "requested compaction summarises beside the turns" do
    id = session_with([reply("ok"), reply("SUMMARY")])
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)

    pid = Agent.whereis(id)
    assert :ok = GenServer.call(pid, :compact)

    summary = summary_of(id)
    assert summary["text"] == "SUMMARY"
    assert summary["through"] >= 1
  end
end
