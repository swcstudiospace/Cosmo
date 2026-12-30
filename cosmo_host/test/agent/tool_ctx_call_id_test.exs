defmodule CosmoHost.Agent.ToolCtxCallIdTest do
  @moduledoc """
  A tool call's context carries the call id, so stream-keyed tools (shell and
  the job tools) can key `ToolStream` by the journal's tool call id.
  """

  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, ToolStream}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  setup do
    put_env(:tool_stream,
      enabled: true,
      chunk_bytes: 16_384,
      max_call_bytes: 4_194_304,
      buffer_chunks: 256
    )

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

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

  test "a tool sees its call id and streams chunks keyed by it" do
    test = self()

    tool = %{
      name: "streamer",
      class: "read",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "test streamer",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, ctx ->
        send(test, {:tool_ctx, ctx})
        ref = ToolStream.begin(ctx.session_id, Map.get(ctx, :call_id), :stdout)
        ToolStream.chunk(ref, "hello\n")
        ToolStream.finish(ref, {:exit, 0})
        {:ok, "streamed"}
      end
    }

    call = %{id: "call-42", name: "streamer", args: %{}}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
       ]}
    )

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [tool],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{id}:call-42")

    {:ok, _} = Agent.submit(id, "go")

    assert_receive {:tool_ctx, ctx}, 5_000
    assert ctx.session_id == id
    assert ctx.call_id == "call-42"

    assert_receive {:tool_chunk, %{session_id: ^id, call_id: "call-42", seq: 1, text: "hello\n"}},
                   5_000

    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000

    assert [%{call_id: "call-42", stream: :stdout, seq: 1, text: "hello\n"}] =
             ToolStream.chunks(id, "call-42")
  end
end
