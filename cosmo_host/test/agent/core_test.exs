defmodule CosmoHost.Agent.CoreTest do
  @moduledoc "The turn core over a port: the transcripts, its limits and its death."

  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Core, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  @crate Path.expand("../../native/cosmo_kernel", __DIR__)
  @transcripts Path.expand("../../../kernel/conformance/turn", __DIR__)

  setup_all do
    target = Path.join(@crate, "target")

    {output, status} =
      System.cmd(
        "cargo",
        ~w(build --release --bin cosmo_turn_port --target-dir) ++ [target],
        cd: @crate,
        stderr_to_stdout: true
      )

    assert status == 0, output
    %{binary: Path.join(target, "release/cosmo_turn_port")}
  end

  setup %{binary: binary} do
    put_env(:agent_core_binary, binary)
  end

  test "every conformance transcript passes through the port, byte for byte as the NIF" do
    paths = Path.wildcard(Path.join(@transcripts, "*.jsonl"))
    assert length(paths) > 30

    for path <- paths do
      steps = steps(path)
      port = play(Core.Port, steps)

      for {step, frames} <- Enum.zip(steps, port) do
        got =
          for frame <- frames do
            frame |> Jason.decode!() |> Map.take(["type", "body"])
          end

        assert got == step.expected, "#{path}:#{step.line}"
      end

      assert port == play(Core.Nif, steps), path
    end
  end

  test "a frame over 1 MiB ends the turn without reaching the core" do
    {:ok, core} = Core.open("run-1")
    assert Core.frame(core, :binary.copy("x", Core.Port.max_frame() + 1)) == {:fatal, []}
    Core.close(core)
  end

  @tag :tmp_dir
  test "the core is given an empty environment", %{tmp_dir: dir} do
    # Stands in for a core: frames what it sees of the variable, then echoes.
    script = Path.join(dir, "stand-in")

    File.write!(script, """
    #!/bin/sh
    printf '\\000\\000\\000\\002%s' "${COSMO_TEST_SECRET:-no}"
    exec /bin/cat
    """)

    File.chmod!(script, 0o755)
    System.put_env("COSMO_TEST_SECRET", "no core may see this")
    on_exit(fn -> System.delete_env("COSMO_TEST_SECRET") end)
    put_env(:agent_core_binary, script)

    {:ok, core} = Core.open("run-1")
    assert Core.frame(core, "event") == {:ok, ["no", "event"]}
    Core.close(core)
  end

  test "the NIF takes over only when the port core cannot start" do
    put_env(:agent_core_binary, "/nonexistent/cosmo_turn_port")
    assert {:ok, {Core.Nif, _}} = Core.open("run-1")

    put_env(:agent_core_fallback, nil)
    assert {:error, _} = Core.open("run-1")
  end

  describe "a session whose core is killed" do
    test "while the model is asked: takes the turn up again" do
      {id, session} = start([:hang, done("after")])
      kill_core(session)

      assert %{"completed" => true} = turn_end(id)
      assert Agent.whereis(id) == session
      assert [%{"text" => "after"}] = entries(id, "assistant")
      assert [_one_input] = entries(id, "input")
    end

    test "while a call waits for approval: asks again and runs it" do
      tool = %{
        name: "deploy",
        class: "execute",
        decision: "ask",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "deploy",
        schema: %{"type" => "object"},
        timeout_ms: 5_000,
        run: fn _args, _context -> {:ok, "deployed"} end
      }

      call = %{id: "c1", name: "deploy", args: %{}}
      use_tool = {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
      {id, session} = start([use_tool, done("after")], tools: [tool])
      assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000

      kill_core(session)
      assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
      :ok = Agent.answer_approval(id, "c1", true, principal: "operator")

      assert %{"completed" => true} = turn_end(id)
      assert [%{"status" => "ok", "content" => "deployed"}] = entries(id, "tool_result")
    end

    test "keeps the turn's limit of model calls" do
      tool = %{
        name: "look",
        class: "read",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "look",
        schema: %{"type" => "object"},
        timeout_ms: 5_000,
        run: fn _args, _context -> {:ok, "seen"} end
      }

      call = %{id: "c1", name: "look", args: %{}}
      use_tool = {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
      script = [use_tool, :hang, use_tool, done("over the limit")]
      {id, session} = start(script, tools: [tool], max_model_calls: 2)
      assert_receive {:agent_event, ^id, %{"kind" => "tool_result"}}, 5_000

      kill_core(session)

      assert %{"completed" => false} = turn_end(id)
      # The first reply, the request lost with the core, and the one that was left.
      assert length(Scripted.requests()) == 3
    end

    test "every time: the turn ends and the session stays" do
      put_env(:agent_core_binary, System.find_executable("false"))
      {id, session} = start([])

      assert %{"reason" => "kernel_lost", "completed" => false} = turn_end(id)
      assert Agent.whereis(id) == session
      assert {:ok, %{"state" => "held", "queued" => 1}} = Agent.status(id)
    end
  end

  defp start(script, opts \\ []) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      [provider: Scripted, tools: [], journal: Journal.Memory, graph: Graph.Memory]
      |> Keyword.merge(opts)
      |> Agent.open_session()

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    {id, Agent.whereis(id)}
  end

  defp kill_core(session) do
    %{turn: %{kernel: {Core.Port, core}}} = :sys.get_state(session)
    {_, 0} = System.cmd("kill", ["-KILL", Integer.to_string(Core.Port.os_pid(core))])
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 5_000
    entry
  end

  defp entries(id, kind) do
    {:ok, transcript} = Agent.transcript(id)
    Enum.filter(transcript, &(&1["kind"] == kind))
  end

  defp done(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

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

  # One core plays one transcript; the frames it answered to each step.
  defp play(implementation, steps) do
    {:ok, core} = implementation.open("run-1")

    answers =
      Enum.map(steps, fn step ->
        {_tag, frames} = implementation.frame(core, step.frame)
        frames
      end)

    implementation.close(core)
    answers
  end

  # The members of an "in" object are kept as written, so that the arguments
  # reach the core unchanged (`kernel/conformance/run.exs`).
  defp steps(path) do
    path
    |> File.stream!()
    |> Stream.with_index(1)
    |> Enum.reduce([], fn {line, number}, steps ->
      line = String.trim(line)

      cond do
        line == "" or String.starts_with?(line, "#") ->
          steps

        match?(%{"in" => _}, Jason.decode!(line)) ->
          [members] =
            Regex.run(~r/\A\{\s*"in"\s*:\s*\{(.*)\}\s*\}\z/s, line, capture: :all_but_first)

          run =
            if Jason.decode!(line)["in"]["run_id"], do: "", else: ~s("run_id":"run-1",)

          frame = ~s({"v":1,"seq":#{length(steps)},#{run}#{members}})
          [%{line: number, frame: frame, expected: []} | steps]

        true ->
          [step | steps] = steps
          [%{step | expected: step.expected ++ [Jason.decode!(line)["out"]]} | steps]
      end
    end)
    |> Enum.reverse()
  end
end
