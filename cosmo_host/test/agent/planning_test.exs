defmodule CosmoHost.Agent.PlanningTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Planning
  alias CosmoHost.Agent.Provider.Scripted

  # A planning session whose prompts are pending until an answer is accepted.
  defmodule FakeUltrathink do
    use Agent

    def start_link(prompts),
      do: Agent.start_link(fn -> %{pending: prompts, answers: []} end, name: __MODULE__)

    def answers, do: Agent.get(__MODULE__, &Enum.reverse(&1.answers))

    def call_tool_full("ultrathink_plan", _args), do: {:ok, state_reply()}

    def call_tool_full("ultrathink_show", %{"key" => key}) do
      stage = if key == "uplift-1", do: "uplift", else: "tot"

      {:ok,
       %{"key" => key, "stage" => stage, "system" => "system #{key}", "user" => "user #{key}"}}
    end

    def call_tool_full("ultrathink_answer", %{"key" => key, "answer" => "bad"}),
      do: {:error, "ultrathink_answer: rejected #{key}"}

    def call_tool_full("ultrathink_answer", %{"key" => key, "answer" => answer}) do
      Agent.update(__MODULE__, fn state ->
        %{pending: List.delete(state.pending, key), answers: [{key, answer} | state.answers]}
      end)

      {:ok, %{"accepted" => true}}
    end

    def call_tool_full("ultrathink_result", _args),
      do: {:ok, %{"status" => "planned", "text" => "THE PLAN"}}

    defp state_reply do
      pending = Agent.get(__MODULE__, & &1.pending)
      status = if pending == [], do: "planned", else: "needs-model"
      %{"sessionId" => "s-1", "status" => status, "pending" => Enum.map(pending, &%{"key" => &1})}
    end
  end

  setup do
    start_supervised!({FakeUltrathink, ["uplift-1", "tot-1"]})
    :ok
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp plan(script, opts \\ []) do
    start_supervised!(%{id: Scripted, start: {Scripted, :start_link, [script]}})
    Planning.plan("#GSDPoteto fix it", Scripted, [ultrathink: FakeUltrathink] ++ opts)
  end

  test "needed? matches #words and a leading /ultrathink only" do
    assert Planning.needed?("please #TrackPlan this")
    assert Planning.needed?("/ultrathink add a cache")

    refute Planning.needed?("fix issue #123")
    refute Planning.needed?("see https://example.org/page#section")
    refute Planning.needed?("see https://example.org/?tab=#section and ?#top")
    refute Planning.needed?("# Heading")
    refute Planning.needed?("run /ultrathink-status for me")
    refute Planning.needed?("what does /ultrathink do")
  end

  test "answers every pending prompt with the raw text and returns the plan" do
    assert {:ok, :planned, "THE PLAN"} = plan([reply("UPLIFT"), reply("THOUGHT")])
    assert FakeUltrathink.answers() == [{"uplift-1", "UPLIFT"}, {"tot-1", "THOUGHT"}]

    assert [first, second] = Scripted.requests()

    assert %{purpose: :planning, system: "system uplift-1", user: "user uplift-1", tools: []} =
             first

    assert second.user == "user tot-1"
  end

  test "a rejected answer is asked again in the next round" do
    assert {:ok, :planned, "THE PLAN"} = plan([reply("UPLIFT"), reply("bad"), reply("THOUGHT")])

    assert Enum.map(Scripted.requests(), & &1.user) ==
             ["user uplift-1", "user tot-1", "user tot-1"]
  end

  test "the request limit returns the accepted uplift as incomplete planning" do
    assert {:ok, :partial, text} = plan([reply("UPLIFT")], max_prompts: 1)
    assert text =~ "INCOMPLETE PLANNING"
    assert text =~ "UPLIFT"
    refute text =~ "THE PLAN"
  end

  test "the token budget ends planning and every reply's usage is reported" do
    test = self()
    opts = [max_tokens: 13, on_usage: &send(test, {:used, &1})]

    assert {:ok, :partial, text} = plan([reply("UPLIFT"), reply("bad")], opts)
    assert text =~ "token budget"
    assert length(Scripted.requests()) == 2
    assert_received {:used, %{"kind" => "usage", "estimated" => true}}
    assert_received {:used, %{"kind" => "usage"}}
  end

  test "a prompt larger than the budget is not sent" do
    assert {:error, reason} = plan([], max_tokens: 5)
    assert reason =~ "token budget"
    assert Scripted.requests() == []
  end

  test "a spent budget makes no model request" do
    assert {:error, reason} = plan([], max_tokens: 0)
    assert reason =~ "token budget"
    assert Scripted.requests() == []
  end

  test "the time limit keeps the accepted uplift when the model stops answering" do
    assert {:ok, :partial, text} = plan([reply("UPLIFT"), :hang], timeout_ms: 300)
    assert text =~ "time limit"
    assert text =~ "UPLIFT"
  end

  test "a model that only fails ends planning with an error" do
    failures = List.duplicate({:error, :unavailable}, 4)
    assert {:error, reason} = plan(failures)
    assert reason =~ "no model answer was accepted"
    assert length(Scripted.requests()) == 4
  end

  test "a capacity refusal is retried" do
    script = [{:error, {:capacity, "busy"}}, reply("UPLIFT"), reply("THOUGHT")]
    assert {:ok, :planned, "THE PLAN"} = plan(script, retry_ms: 1)
  end
end
