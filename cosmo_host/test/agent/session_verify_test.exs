defmodule CosmoHost.Agent.SessionVerifyTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Frame, Graph, Journal, Tools}
  alias CosmoHost.Agent.Provider.Scripted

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
    start_supervised!(
      {Scripted, [call, {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}]}
    )

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: tools,
        journal: Journal.Memory,
        graph: Graph.Memory
      )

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
    output = String.duplicate("x", 70_000)
    id = open([tool("echo", "read", "allow", output)], use_tool("echo"))
    {result, _outcome} = run(id)

    assert %{"status" => "ok", "verify" => %{"verdict" => "truncated"}} = result
    assert byte_size(result["content"]) == Frame.result_cap()
    assert String.ends_with?(result["content"], Frame.result_marker())
  end

  test "a verifier that cannot answer runs nothing" do
    id = open([tool("echo", "read", "allow", "pong")], use_tool("echo"))
    previous = Application.fetch_env(:cosmo_host, :agent_verify_binary)
    Application.put_env(:cosmo_host, :agent_verify_binary, "/nonexistent/cosmo_verify_port")

    on_exit(fn ->
      case previous do
        {:ok, path} -> Application.put_env(:cosmo_host, :agent_verify_binary, path)
        :error -> Application.delete_env(:cosmo_host, :agent_verify_binary)
      end
    end)

    {result, _outcome} = run(id)

    assert %{
             "status" => "failed",
             "content" => "verification failed (verifier_unavailable): nothing was run",
             "verify" => %{"verdict" => "failed", "reason" => "verifier_unavailable"}
           } = result

    refute_received {:ran, "echo"}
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

  test "a skill load is verified against the manifest" do
    tools = Enum.filter(Tools.default(), &(&1.name == "skill_read"))
    id = open(tools, use_tool("skill_read", %{"id" => "commands/audit"}))
    {result, _outcome} = run(id)

    assert %{"status" => "ok", "verify" => %{"verdict" => "verified"}} = result
  end
end
