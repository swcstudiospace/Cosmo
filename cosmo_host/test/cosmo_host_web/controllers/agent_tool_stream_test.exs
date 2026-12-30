defmodule CosmoHostWeb.AgentToolStreamTest do
  @moduledoc """
  The operator's live tool-output routes: the replay endpoint and the SSE
  stream (buffered chunks, live broadcasts, and the `done` event).
  """

  use CosmoHostWeb.ConnCase, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, ToolStream}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  @token "test-tool-stream-token-not-a-real-secret"

  setup %{conn: conn} do
    name = "cosmo-tool-stream-#{System.pid()}-#{System.unique_integer([:positive])}"
    tmp = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(tmp)
    token = Path.join(tmp, "token")
    File.write!(token, @token <> "\n")
    File.chmod!(token, 0o600)

    put_env(CosmoHost.OperatorSurface, token_path: token)

    put_env(:tool_stream,
      enabled: true,
      chunk_bytes: 16_384,
      max_call_bytes: 4_194_304,
      buffer_chunks: 256
    )

    on_exit(fn -> File.rm_rf!(tmp) end)

    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    %{api: put_req_header(conn, "authorization", "Bearer " <> @token)}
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

  defp open_session do
    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    id
  end

  defp stream_chunks(id, call_id, texts) do
    ref = ToolStream.begin(id, call_id, :stdout)
    Enum.each(texts, fn text -> ToolStream.chunk(ref, text) end)
    ToolStream.finish(ref, {:exit, 0})
  end

  defp sse_events(body) do
    body
    |> String.split("\n\n", trim: true)
    |> Enum.map(fn block ->
      [event_line, data_line] = String.split(block, "\n", parts: 2)
      "event: " <> event = event_line
      "data: " <> data = data_line
      {event, Jason.decode!(data)}
    end)
  end

  test "replay returns buffered chunks in seq order and honours after", %{api: api} do
    id = open_session()
    stream_chunks(id, "call-1", ["one\n", "two\n", "three\n"])

    assert %{"ok" => true, "chunks" => chunks} =
             api |> get("/agent/sessions/#{id}/tool_calls/call-1/chunks") |> json_response(200)

    assert Enum.map(chunks, & &1["seq"]) == [1, 2, 3]
    assert Enum.map(chunks, & &1["text"]) == ["one\n", "two\n", "three\n"]
    assert Enum.all?(chunks, &(&1["stream"] == "stdout"))

    assert %{"ok" => true, "chunks" => after_chunks} =
             api
             |> get("/agent/sessions/#{id}/tool_calls/call-1/chunks?after=2")
             |> json_response(200)

    assert Enum.map(after_chunks, & &1["seq"]) == [3]
    assert hd(after_chunks)["text"] == "three\n"
  end

  test "the stream replays, forwards live chunks and ends with done", %{api: api} do
    put_env(:tool_stream_sse_idle_ms, 100)
    id = open_session()
    call_id = "call-1"
    topic = "tool_stream:#{id}:#{call_id}"
    stream_chunks(id, call_id, ["early\n"])

    live = %{session_id: id, call_id: call_id, stream: :stdout, seq: 2, text: "late\n"}

    broadcaster =
      Task.async(fn ->
        for _ <- 1..20 do
          Process.sleep(10)
          Phoenix.PubSub.broadcast(CosmoHost.PubSub, topic, {:tool_chunk, live})
        end
      end)

    conn = get(api, "/agent/sessions/#{id}/tool_calls/#{call_id}/stream?after=0")
    Task.await(broadcaster, 5_000)

    body = response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["no-cache"]
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "text/event-stream"

    events = sse_events(body)
    chunks = for {"chunk", data} <- events, do: data

    assert %{"seq" => 1, "stream" => "stdout", "text" => "early\n"} in chunks
    assert %{"seq" => 2, "stream" => "stdout", "text" => "late\n"} in chunks
    assert List.last(events) == {"done", %{}}
  end

  test "the stream honours after on replay", %{api: api} do
    put_env(:tool_stream_sse_idle_ms, 20)
    id = open_session()
    stream_chunks(id, "call-1", ["one\n", "two\n"])

    conn = get(api, "/agent/sessions/#{id}/tool_calls/call-1/stream?after=1")

    assert [{"chunk", %{"seq" => 2, "text" => "two\n"}}, {"done", %{}}] =
             sse_events(response(conn, 200))
  end

  test "the stream endpoints are operator-only", %{conn: conn} do
    id = "agt-0000000000000000"

    assert conn |> get("/agent/sessions/#{id}/tool_calls/call-1/stream") |> json_response(401)
    assert conn |> get("/agent/sessions/#{id}/tool_calls/call-1/chunks") |> json_response(401)
  end

  test "an unknown session is 404", %{api: api} do
    id = "agt-0000000000000000"

    assert %{"ok" => false, "error" => "no such session"} =
             api
             |> get("/agent/sessions/#{id}/tool_calls/call-1/stream")
             |> json_response(404)

    assert %{"ok" => false, "error" => "no such session"} =
             api
             |> get("/agent/sessions/#{id}/tool_calls/call-1/chunks")
             |> json_response(404)
  end
end
