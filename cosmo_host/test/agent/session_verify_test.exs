defmodule CosmoHost.Agent.SessionVerifyTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Frame, Graph, Journal, Tools}

  # Replies are kept per session. `Provider.Scripted` is one named process, so a session left
  # over from another test (a compaction summary, say) can take a reply out of its script.
  defmodule OwnScript do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(%{session_id: id}, reply_to, ref) do
      {entry, rest} =
        List.pop_at(:persistent_term.get({__MODULE__, id}, []), 0, {:error, :script_exhausted})

      :persistent_term.put({__MODULE__, id}, rest)
      send(reply_to, {:agent_model, ref, entry})
      :ok
    end
  end

  defp tool(name, class, decision, output) do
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
        {:ok, output}
      end
    }
  end

  defp use_tool(name, args \\ %{}) do
    call = %{id: "c1", name: name, args: args}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end

  defp open(tools, call) do
    {:ok, id} =
      Agent.open_session(
        provider: OwnScript,
        tools: tools,
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    done = {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
    :persistent_term.put({OwnScript, id}, [call, done])
    on_exit(fn -> :persistent_term.erase({OwnScript, id}) end)
    :ok = Agent.subscribe(id)
    id
  end

  defp run(id) do
    {:ok, _input} = Agent.submit(id, "go")
    finish(id)
  end

  defp finish(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    {:ok, records} = Journal.Memory.load(id)
    result = Enum.find(records, &(&1["kind"] == "tool_result"))
    {result, Enum.find(records, &(&1["kind"] == "outcome"))}
  end

  test "a call records that it was verified" do
    id = open([tool("echo", "read", "allow", "pong")], use_tool("echo"))
    {result, outcome} = run(id)

    assert %{"status" => "ok", "content" => "pong"} = result
    assert %{"verdict" => "verified", "reason" => "ok", "sha256" => <<_::512>>} = result["verify"]
    assert outcome["verify"] == result["verify"]
  end

  test "an oversized result is cut with the marker and recorded as truncated" do
    # A-07 spill replaces a journal tool-result body above :agent_spill_bytes
    # (default 16_384) with a reference record; lift the threshold here so the
    # Frame result cap and its marker are what this test observes.
    put_env(:agent_spill_bytes, 1_000_000)
    output = String.duplicate("x", 70_000)
    id = open([tool("echo", "read", "allow", output)], use_tool("echo"))
    {result, _outcome} = run(id)

    assert %{"status" => "ok", "verify" => %{"verdict" => "truncated"}} = result
    assert byte_size(result["content"]) == Frame.result_cap()
    assert String.ends_with?(result["content"], Frame.result_marker())
  end

  test "a verifier that cannot answer runs nothing" do
    id = open([tool("echo", "read", "allow", "pong")], use_tool("echo"))
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")

    {result, _outcome} = run(id)

    assert %{
             "status" => "failed",
             "content" => "verification failed (verifier_unavailable): nothing was run",
             "verify" => %{"verdict" => "failed", "reason" => "verifier_unavailable"}
           } = result

    refute_received {:ran, "echo"}
  end

  test "under :record a verifier that cannot answer keeps the result and journals it" do
    put_env(:agent_verify_calls, :record)
    id = open([tool("echo", "read", "allow", "pong")], use_tool("echo"))
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")

    {result, outcome} = run(id)

    assert %{"status" => "ok", "content" => "pong"} = result

    assert %{"verdict" => "failed", "reason" => "verifier_unavailable"} = outcome["verify"]
    assert_received {:ran, "echo"}
  end

  test "under :off a call is not verified" do
    put_env(:agent_verify_calls, :off)
    id = open([tool("echo", "read", "allow", "pong")], use_tool("echo"))
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")

    {result, outcome} = run(id)

    assert %{"status" => "ok", "content" => "pong"} = result
    refute Map.has_key?(result, "verify")
    refute Map.has_key?(outcome, "verify")
    assert_received {:ran, "echo"}
  end

  test "an external tool runs only once approved, then verifies" do
    id = open([tool("post", "external", "allow", "posted")], use_tool("post"))
    {:ok, _input} = Agent.submit(id, "go")

    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
    refute_received {:ran, "post"}

    :ok = Agent.answer_approval(id, "c1", true, principal: "operator")
    {result, _outcome} = finish(id)

    assert %{"status" => "ok", "verify" => %{"verdict" => "verified"}} = result
    assert_received {:ran, "post"}
  end

  test "under :enforce a tool list is refused when the verifier cannot answer" do
    put_env(:agent_verify_binary, "/nonexistent/cosmo_verify_port")

    assert {:error, {:invalid_tool, %{name: "echo"}}} =
             Tools.validate([tool("echo", "read", "allow", "pong")])
  end

  test "a result that fails its check is replaced after the call ran" do
    bogus = Map.put(tool("echo", "read", "allow", "{}"), :verify, "skill")
    id = open([bogus], use_tool("echo", %{"id" => "commands/audit"}))
    {result, outcome} = run(id)

    assert %{
             "status" => "failed",
             "content" =>
               "verification failed (skill_wrong_skill): the call ran and may have had effects",
             "verify" => %{"verdict" => "failed", "reason" => "skill_wrong_skill"}
           } = result

    assert outcome["verify"] == result["verify"]
    assert_received {:ran, "echo"}
  end

  test "a skill load is verified against the manifest" do
    tools = Enum.filter(Tools.default(), &(&1.name == "skill_read"))
    id = open(tools, use_tool("skill_read", %{"id" => "commands/audit"}))
    {result, _outcome} = run(id)

    assert %{"status" => "ok", "verify" => %{"verdict" => "verified"}} = result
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
