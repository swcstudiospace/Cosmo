defmodule CosmoHost.Agent.LearningTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Learning
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Learning.Episodes

  @modules [provider: Scripted, journal: Journal.Memory, graph: Graph.Memory]

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp echo do
    %{
      name: "echo",
      class: "read",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "echo",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _context -> {:ok, "pong"} end
    }
  end

  defp start(script, every) do
    start_supervised!({Scripted, script})

    learning =
      start_supervised!({Learning, name: nil, review_every: every, session_opts: @modules})

    :ok = Learning.subscribe()
    :ok = Agent.subscribe_turns()
    {:ok, id} = Agent.open_session([tools: [echo()]] ++ @modules)
    {learning, id}
  end

  defp turn(learning, id) do
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_learned, ^learning, ^id, info}, 2_000
    info
  end

  defp review_ended(review) do
    assert_receive {:agent_turn, ^review, %{"kind" => "review"}}, 2_000
  end

  test "a primary turn is recorded as a closed episode with its tool results" do
    call = %{id: "c1", name: "echo", args: %{}}
    use_echo = {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
    {learning, id} = start([use_echo, reply("done")], 10)

    assert %{episode: episode, review: nil} = turn(learning, id)
    assert episode == "agent-#{id}-t1"

    assert {:ok, %{"state" => "closed", "invocations" => [%{"tool" => "echo", "count" => 1}]}} =
             Episodes.get_episode(episode)

    assert Process.alive?(learning)
  end

  test "the Nth primary turn opens exactly one bounded review" do
    {learning, id} = start([reply("one"), reply("two"), reply("nothing to keep")], 2)

    assert %{review: nil} = turn(learning, id)
    assert %{review: review} = turn(learning, id)
    assert is_binary(review)
    review_ended(review)

    assert [_, _, request] = Scripted.requests()
    assert request.session_id == review
    assert Enum.map(request.tools, & &1.name) == ["memory", "lesson_mint"]
    assert [%{role: "user", content: prompt}] = request.messages
    assert prompt =~ "[user] go"
    assert prompt =~ "[assistant] two"

    assert {:ok, %{"kind" => "review", "parent" => ^id}} = Agent.status(review)
  end

  test "a review's own turn is not learnt from" do
    {learning, id} = start([reply("one"), reply("nothing to keep")], 1)

    assert %{review: review} = turn(learning, id)
    review_ended(review)
    _ = :sys.get_state(learning)

    refute_received {:agent_learned, ^learning, ^review, _}
    assert length(Scripted.requests()) == 2
  end
end
