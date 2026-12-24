defmodule CosmoHost.TracingTest do
  use CosmoHostWeb.ConnCase, async: false

  alias CosmoHost.{Agent, Tracing}

  @token "test-trace-token-not-a-real-secret"

  setup %{conn: conn} do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-trace-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)

    previous = Application.fetch_env(:cosmo_host, CosmoHost.OperatorSurface)
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      File.rm(path)

      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, old)
        :error -> Application.delete_env(:cosmo_host, CosmoHost.OperatorSurface)
      end
    end)

    %{api: put_req_header(conn, "authorization", "Bearer " <> @token)}
  end

  defp emit(session_id, turn, kind, phase, extra) do
    :telemetry.execute(
      [:cosmo, :agent, kind, phase],
      %{duration: System.convert_time_unit(2, :millisecond, :native)},
      Map.merge(%{trace_id: "#{session_id}/#{turn}", session_id: session_id, turn: turn}, extra)
    )
  end

  defp unique, do: "trace-#{System.unique_integer([:positive])}"

  test "keeps the spans of one trace in order, without unlisted metadata" do
    id = unique()
    emit(id, 1, :tool, :stop, %{name: "probe", ok: false, args: %{"secret" => "x"}})
    emit(id, 1, :turn, :stop, %{reason: :text_response})

    assert [tool, turn] = Tracing.recent(id <> "/")

    assert %{"span" => "tool", "name" => "probe", "ok" => false, "duration_us" => 2_000} = tool
    refute Map.has_key?(tool, "args")
    assert %{"span" => "turn", "reason" => "text_response"} = turn
  end

  test "drops the oldest spans past the limit" do
    id = unique()
    for turn <- 1..(Tracing.limit() + 5), do: emit(id, turn, :model, :stop, %{})

    spans = Tracing.recent(id <> "/")
    assert length(spans) == Tracing.limit()
    assert hd(spans)["turn"] == 6
  end

  test "the trace route returns only that session's spans", %{api: api} do
    {:ok, id} = Agent.open_session(tools: [])
    emit(id, 7, :journal, :stop, %{name: "append"})
    emit(unique(), 7, :journal, :stop, %{name: "other"})

    body = json_response(get(api, "/agent/sessions/#{id}/trace"), 200)

    assert [%{"name" => "append", "trace_id" => trace_id}] =
             Enum.filter(body["spans"], &(&1["turn"] == 7))

    assert trace_id == id <> "/7"
  end

  test "the trace route needs the operator and a known session", %{conn: conn, api: api} do
    unknown = "/agent/sessions/agt-0000000000000000/trace"

    assert json_response(get(conn, unknown), 401)["ok"] == false
    assert json_response(get(api, unknown), 404)["ok"] == false
  end
end
