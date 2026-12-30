defmodule CosmoHost.Agent.ToolStreamTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.ToolStream
  alias CosmoHost.Agent.Tools

  setup do
    root =
      Path.join(System.tmp_dir!(), "cosmo-tool-stream-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    put_env(:agent_workspace, root)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root}
  end

  defp config(overrides) do
    put_env(
      :tool_stream,
      Keyword.merge(
        [enabled: true, chunk_bytes: 16_384, max_call_bytes: 4_194_304, buffer_chunks: 256],
        overrides
      )
    )
  end

  defp session_id, do: "agt-stream-#{System.unique_integer([:positive])}"

  test "chunks arrive before the command exits, and the shell tool still returns its output", %{
    root: root
  } do
    config([])
    put_env(:agent_bwrap, System.find_executable("bwrap"))
    session = session_id()
    call_id = "call-#{System.unique_integer([:positive])}"
    topic = "tool_stream:#{session}:#{call_id}"
    Phoenix.PubSub.subscribe(CosmoHost.PubSub, topic)

    tool = wait_for_shell_tool()
    assert tool

    task =
      Task.async(fn ->
        tool.run.(
          %{"command" => "printf 'early\\n'; sleep 3; printf 'late\\n'"},
          %{session_id: session, call_id: call_id}
        )
      end)

    assert_receive {:tool_chunk,
                    %{
                      session_id: ^session,
                      call_id: ^call_id,
                      stream: :stdout,
                      seq: 1,
                      text: "early\n"
                    }},
                   60_000

    assert Task.yield(task, 0) == nil
    assert {:ok, output} = Task.await(task, 30_000)
    assert output =~ "early\n"
    assert output =~ "late\n"
  end

  test "the shell tool returns full output with streaming enabled and disabled", %{} do
    put_env(:agent_bwrap, System.find_executable("bwrap"))

    for enabled <- [true, false] do
      config(enabled: enabled, chunk_bytes: 16_384)
      session = session_id()
      call_id = "call-#{System.unique_integer([:positive])}"
      Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{session}:#{call_id}")
      tool = wait_for_shell_tool()
      assert tool

      assert {:ok, output} =
               tool.run.(
                 %{"command" => "echo hi; echo err >&2"},
                 %{session_id: session, call_id: call_id}
               )

      assert output =~ "hi\n"
      assert output =~ "err\n"

      if enabled do
        assert_receive {:tool_chunk, %{stream: :stdout, text: "hi\n"}}, 5_000
        assert_receive {:tool_chunk, %{stream: :stderr, text: "err\n"}}, 5_000
      else
        refute_receive {:tool_chunk, _}, 300
      end
    end
  end

  test "masks bearer tokens, including one split across two chunks" do
    config([])
    session = session_id()
    Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{session}:call-1")

    secret = String.duplicate("s3cretValue", 2)
    head = binary_part(secret, 0, 9)
    tail = binary_part(secret, 9, byte_size(secret) - 9)

    ref = ToolStream.begin(session, "call-1", :stdout)
    ToolStream.chunk(ref, "before\nAuthorization: Bearer " <> head)
    assert_receive {:tool_chunk, %{text: "before\n"}}, 500

    ToolStream.chunk(ref, tail <> "\nafter\n")
    assert_receive {:tool_chunk, %{text: masked}}, 500
    assert masked =~ "Authorization: Bearer "
    assert masked =~ "********"
    assert masked =~ "after\n"
    refute masked =~ "s3cret"
    refute masked =~ secret

    ToolStream.finish(ref, {:exit, 0})

    joined =
      session
      |> ToolStream.chunks("call-1")
      |> Enum.map_join(& &1.text)

    refute joined =~ "s3cret"
    refute joined =~ secret
  end

  test "truncates at max_call_bytes, emits one marker and then stops" do
    config(chunk_bytes: 4, max_call_bytes: 8)
    session = session_id()
    Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{session}:call-1")

    ref = ToolStream.begin(session, "call-1", :stdout)
    ToolStream.chunk(ref, "abcdefghij\n")
    ToolStream.chunk(ref, "more\n")

    chunks = ToolStream.chunks(session, "call-1")
    assert Enum.map(chunks, & &1.seq) == [1, 2, 3]
    assert Enum.map(chunks, & &1.text) == ["abcd", "efgh", "... truncated ..."]
    refute_receive {:tool_chunk, %{text: "more" <> _}}, 100
    assert length(ToolStream.chunks(session, "call-1")) == 3
  end

  test "a dead subscriber does not stop streaming" do
    config([])
    session = session_id()
    topic = "tool_stream:#{session}:call-1"

    {dead, ref} =
      spawn_monitor(fn ->
        Phoenix.PubSub.subscribe(CosmoHost.PubSub, topic)
      end)

    assert_receive {:DOWN, ^ref, :process, ^dead, _}, 1_000

    Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{session}")
    stream = ToolStream.begin(session, "call-1", :stdout)
    ToolStream.chunk(stream, "still works\n")

    assert_receive {:tool_chunk, %{seq: 1, text: "still works\n"}}, 500
    assert Process.alive?(Process.whereis(ToolStream))
  end

  test "replay returns chunks after a sequence in order, including a flushed tail" do
    config([])
    session = session_id()

    ref = ToolStream.begin(session, "call-1", :stdout)
    ToolStream.chunk(ref, "one\n")
    ToolStream.chunk(ref, "two\n")
    ToolStream.chunk(ref, "three")
    assert ToolStream.chunks(session, "call-1") |> Enum.map(& &1.text) == ["one\n", "two\n"]

    ToolStream.finish(ref, {:exit, 0})

    all = ToolStream.chunks(session, "call-1")
    assert Enum.map(all, & &1.seq) == [1, 2, 3]
    assert Enum.map(all, & &1.text) == ["one\n", "two\n", "three"]

    after_one = ToolStream.chunks(session, "call-1", 1)
    assert Enum.map(after_one, & &1.seq) == [2, 3]
    assert Enum.map(after_one, & &1.text) == ["two\n", "three"]
    assert ToolStream.chunks(session, "call-1", 3) == []
    assert ToolStream.chunks(session, "other-session", "call-1") == []
  end

  test "keeps only the configured last chunks per call" do
    config(buffer_chunks: 2)
    session = session_id()

    ref = ToolStream.begin(session, "call-1", :stdout)
    for line <- ["a\n", "b\n", "c\n"], do: ToolStream.chunk(ref, line)

    assert ToolStream.chunks(session, "call-1") |> Enum.map(& &1.text) == ["b\n", "c\n"]
  end

  # The shell tool roster is empty until the bwrap probe passes; under host load
  # the probe can time out once, so wait briefly for it.
  defp wait_for_shell_tool(attempts \\ 20) do
    case Tools.lookup(Tools.Shell.tools(), "shell") do
      nil when attempts > 0 ->
        Process.sleep(500)
        wait_for_shell_tool(attempts - 1)

      tool ->
        tool
    end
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
