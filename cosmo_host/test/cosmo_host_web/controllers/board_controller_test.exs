defmodule CosmoHostWeb.BoardControllerTest do
  # The token paths, the grants, the canonical side and the in-memory
  # store are all process-global.
  use CosmoHostWeb.ConnCase, async: false

  import CosmoHost.BoardFixture

  alias CosmoHost.Board

  @connector "test-connector-token-not-a-real-secret"
  @operator "test-operator-token-not-a-real-secret"

  setup do
    connector_path = token_file(@connector)
    operator_path = token_file(@operator)
    keys = [CosmoHost.ConnectorSurface, CosmoHost.OperatorSurface, Board]
    previous = Map.new(keys, &{&1, Application.fetch_env(:cosmo_host, &1)})
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: operator_path)
    Application.delete_env(:cosmo_host, Board)
    grant(connector_path, [])
    Board.Ledger.reset_memory()

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:cosmo_host, key, value)
        {key, :error} -> Application.delete_env(:cosmo_host, key)
      end)

      File.rm(connector_path)
      File.rm(operator_path)
    end)

    %{path: connector_path}
  end

  defp token_file(token) do
    path =
      Path.join(System.tmp_dir!(), "cosmo-board-token-#{System.unique_integer([:positive])}")

    File.write!(path, token <> "\n")
    File.chmod!(path, 0o600)
    path
  end

  defp grant(path, tools) do
    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
      token_path: path,
      allow_tools: tools
    )
  end

  defp host_canonical, do: Application.put_env(:cosmo_host, Board, canonical: :host)

  defp send_body(conn, path, body, type, token) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", type)
    |> post(path, body)
  end

  defp write(conn, path, attrs, token \\ @connector),
    do: send_body(conn, path, Jason.encode!(attrs), "application/json", token)

  defp mirror(conn, body),
    do: send_body(conn, "/connector/board/mirror", body, "application/octet-stream", @connector)

  defp rows do
    for kind <- [:tasks, :waves, :entries, :mirror], do: Board.Ledger.all(kind)
  end

  # Valid attributes, so only the guard under test can refuse them.
  @writes [
    {"/connector/board/tasks",
     %{"title" => "t", "prompt" => "p", "waves" => [%{"title" => "w"}]}},
    {"/connector/board/tasks/1/waves", %{"title" => "w"}},
    {"/connector/board/waves/2/status", %{"status" => "done"}},
    {"/connector/board/tasks/1/updates", %{"body" => "b"}},
    {"/connector/board/tasks/1/calls", %{"toolName" => "bash", "summary" => "s"}},
    {"/connector/board/tasks/1/calls/4/complete", %{"body" => "b", "toolStatus" => "ok"}},
    {"/connector/board/tasks/1/calls/4/heartbeat", %{}}
  ]

  test "without a grant every board route is a 403 and the board is unchanged", %{
    conn: conn,
    path: path
  } do
    {:ok, _} = Board.import_payload(payload())
    before = rows()
    newer = Jason.encode!(export([task(9)], [], [], "2026-12-02T00:00:00.000Z"))

    assert json_response(mirror(conn, newer), 403)["error"] =~ "board_mirror"
    grant(path, ["board_write"])
    assert json_response(mirror(conn, newer), 403)["error"] =~ "board_mirror"
    assert rows() == before

    host_canonical()

    for tools <- [[], ["board_mirror"]], {route, attrs} <- @writes do
      grant(path, tools)
      assert json_response(write(conn, route, attrs), 403)["error"] =~ "board_write"
    end

    assert rows() == before
  end

  test "board routes need the connector token; replies need the operator's", %{
    conn: conn,
    path: path
  } do
    grant(path, ["board_write", "board_mirror"])
    host_canonical()
    {route, attrs} = hd(@writes)

    assert json_response(write(conn, route, attrs, "wrong"), 401)
    assert json_response(post(conn, "/connector/board/mirror"), 401)
    assert json_response(write(conn, "/board/tasks/1/replies", %{"body" => "b"}), 401)
    assert {:ok, []} = Board.list_tasks()

    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
      token_path: "/nonexistent/omega-host-connector-token"
    )

    assert json_response(write(conn, route, attrs), 404)["error"] =~ "not configured"
  end

  test "writes are refused while the Space is canonical", %{conn: conn, path: path} do
    {:ok, _} = Board.import_payload(payload())
    before = rows()
    grant(path, ["board_write"])

    for {route, attrs} <- @writes do
      assert json_response(write(conn, route, attrs), 409)["error"] == "space_is_canonical"
    end

    reply = write(conn, "/board/tasks/1/replies", %{"body" => "b"}, @operator)
    assert json_response(reply, 409)["error"] == "space_is_canonical"
    assert rows() == before
  end

  test "each write route round-trips", %{conn: conn, path: path} do
    grant(path, ["board_write"])
    host_canonical()

    ok = fn route, attrs -> json_response(write(conn, route, attrs), 200) end

    assert %{"ok" => true, "id" => task} =
             ok.("/connector/board/tasks", %{
               "title" => "t",
               "prompt" => "p",
               "waves" => [%{"title" => "first"}]
             })

    base = "/connector/board/tasks/#{task}"
    assert %{"id" => wave} = ok.(base <> "/waves", %{"title" => "second"})
    assert %{"ok" => true} = ok.("/connector/board/waves/#{wave}/status", %{"status" => "done"})
    assert %{"id" => update} = ok.(base <> "/updates", %{"body" => "halfway"})

    assert %{"id" => call} =
             ok.(base <> "/calls", %{"toolName" => "bash", "summary" => "run tests"})

    assert %{"ok" => true} = ok.(base <> "/calls/#{call}/heartbeat", %{})
    done = %{"body" => "passed", "toolStatus" => "ok"}
    assert %{"id" => ^call} = ok.(base <> "/calls/#{call}/complete", done)

    again = write(conn, base <> "/calls/#{call}/complete", done)
    assert json_response(again, 409)["error"] == "already_completed"

    reply = write(conn, "/board/tasks/#{task}/replies", %{"body" => "thanks"}, @operator)
    assert %{"ok" => true, "id" => reply_id} = json_response(reply, 200)

    assert {:ok, detail} = Board.get_task(task)

    assert Enum.map(detail.waves, &{&1.title, &1.status}) ==
             [{"first", "running"}, {"second", "done"}]

    entries = Map.new(detail.entries, &{&1.id, &1})
    assert %{kind: "update", body: "halfway"} = entries[update]
    assert %{kind: "tool_call", tool_status: "ok", body: "passed"} = entries[call]
    assert entries[call].heartbeat_at
    assert %{kind: "reply", author: "user", body: "thanks"} = entries[reply_id]
  end

  test "a retry under one Idempotency-Key answers the same id", %{conn: conn, path: path} do
    grant(path, ["board_write"])
    host_canonical()
    {route, attrs} = hd(@writes)

    post_keyed = fn route, attrs ->
      conn
      |> put_req_header("idempotency-key", "retry-1")
      |> write(route, attrs)
      |> json_response(200)
    end

    %{"id" => task} = post_keyed.(route, attrs)
    assert %{"id" => ^task} = post_keyed.(route, attrs)

    calls = "/connector/board/tasks/#{task}/calls"
    call = %{"toolName" => "bash", "summary" => "s"}
    %{"id" => id} = post_keyed.(calls, call)
    assert %{"id" => ^id} = post_keyed.(calls, call)

    assert {:ok, [_]} = Board.list_tasks()
    assert {:ok, detail} = Board.get_task(task)
    assert Enum.map(detail.entries, & &1.kind) == ["prompt", "tool_call"]
  end

  test "bad input is a 400 and an unknown or malformed id a 404", %{conn: conn, path: path} do
    grant(path, ["board_write", "board_mirror"])

    assert json_response(mirror(conn, "{"), 400)["error"] =~ "not JSON"
    assert json_response(mirror(conn, "{}"), 400)["error"] =~ "tasks"

    host_canonical()
    assert json_response(write(conn, "/connector/board/tasks", %{}), 400)["ok"] == false

    for route <- ["/connector/board/tasks/99/updates", "/connector/board/tasks/x/updates"] do
      assert json_response(write(conn, route, %{"body" => "b"}), 404)["error"] == "not_found"
    end
  end

  test "a body no parser reads is a 400 on every write route", %{conn: conn, path: path} do
    {:ok, _} = Board.import_payload(payload())
    before = rows()
    grant(path, ["board_write"])
    host_canonical()

    # The heartbeat takes no body.
    routes =
      for(
        {route, _} <- @writes,
        not String.ends_with?(route, "heartbeat"),
        do: {route, @connector}
      ) ++
        [{"/board/tasks/1/replies", @operator}]

    for {route, token} <- routes do
      response = send_body(conn, route, "body=b", "text/plain", token)
      assert json_response(response, 400)["ok"] == false
    end

    assert rows() == before
  end

  test "the mirror imports once, converges, and refuses an older export", %{
    conn: conn,
    path: path
  } do
    grant(path, ["board_mirror"])
    Board.Flow.subscribe()
    # Trailing blanks take the body past `Plug.Parsers`' 8 MB.
    body = Jason.encode!(payload()) <> String.duplicate(" ", 8_000_001)

    first = json_response(mirror(conn, body), 200)
    assert first["ok"]
    assert Enum.map(~w(tasks waves entries), &first[&1]["inserted"]) == [3, 4, 4]
    assert_receive {:board, :mirror, :imported, nil}

    again = json_response(mirror(conn, body), 200)

    for table <- ~w(tasks waves entries) do
      assert %{"inserted" => 0, "updated" => 0, "deleted" => 0} = again[table]
    end

    older = export([task(9)], [], [], "2026-11-01T00:00:00.000Z")
    assert json_response(mirror(conn, Jason.encode!(older)), 409)["error"] == "stale_export"

    host_canonical()
    assert json_response(mirror(conn, body), 409)["error"] == "host_is_canonical"
    assert {:ok, tasks} = Board.list_tasks()
    assert Enum.map(tasks, & &1.id) == [3, 2, 1]
  end
end
