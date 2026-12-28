defmodule CosmoHostWeb.BoardLiveTest do
  @moduledoc "The read-only board: list, status columns, search, mirror stamp."
  # The token paths, the grants, the canonical side and the in-memory store
  # are all process-global.
  use CosmoHostWeb.ConnCase, async: false

  import CosmoHost.BoardFixture
  import Phoenix.LiveViewTest

  alias CosmoHost.Board

  @token "test-board-token-not-a-real-secret"
  @connector "test-connector-token-not-a-real-secret"

  setup %{conn: conn} do
    operator_path = token_file(@token)
    connector_path = token_file(@connector)
    keys = [CosmoHost.OperatorSurface, CosmoHost.ConnectorSurface, Board, Board.Ledger]
    previous = Map.new(keys, &{&1, Application.fetch_env(:cosmo_host, &1)})
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: operator_path)

    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
      token_path: connector_path,
      allow_tools: ["board_mirror"]
    )

    Application.delete_env(:cosmo_host, Board)
    Board.Ledger.reset_memory()

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:cosmo_host, key, value)
        {key, :error} -> Application.delete_env(:cosmo_host, key)
      end)

      File.rm(operator_path)
      File.rm(connector_path)
    end)

    auth = Plug.BasicAuth.encode_basic_auth("operator", @token)
    %{conn: put_req_header(conn, "authorization", auth)}
  end

  defp token_file(token) do
    path =
      Path.join(System.tmp_dir!(), "cosmo-board-live-token-#{System.unique_integer([:positive])}")

    File.write!(path, token <> "\n")
    File.chmod!(path, 0o600)
    path
  end

  defp import!(payload), do: {:ok, _} = Board.import_payload(payload)

  defp mirrored_at do
    {:ok, %{mirrored_at: at}} = Board.mirror_stamp()
    at
  end

  defp stamp(view), do: view |> element("#mirror-stamp") |> render()

  defp search(view, params),
    do: view |> form("#board-search", params) |> render_submit()

  test "the list shows status lines, wave counts and badges, and links to the task", %{
    conn: conn
  } do
    call =
      entry(9, 4, "tool_call", "compiling", %{"toolName" => "bash", "toolStatus" => "running"})

    data = payload()

    import!(%{
      data
      | "tasks" => data["tasks"] ++ [task(4)],
        "waves" => data["waves"] ++ [wave(5, 4, 1, "running")],
        "entries" => data["entries"] ++ [call]
    })

    {:ok, view, _html} = live(conn, "/console/board")

    blocked = view |> element("#task-1") |> render()
    assert blocked =~ "Wave 2 of 3 BLOCKED — 1 of 3 waves ticked"
    assert blocked =~ "1/3 waves"
    assert has_element?(view, "#task-1 [data-status=blocked]")
    refute has_element?(view, "#task-1 [data-liveness]")
    assert has_element?(view, "#task-2 [data-status=done]")
    # The running call's heartbeat is long past, so it is not LIVE.
    assert has_element?(view, "#task-4 [data-liveness=stalled]")
    refute has_element?(view, "form:not(#board-search), [phx-click]")

    assert {:error, {:live_redirect, %{to: "/console/board/1"}}} =
             view |> element("#task-1 a") |> render_click()
  end

  test "the board view puts each task in its status column", %{conn: conn} do
    import!(payload())
    {:ok, view, _html} = live(conn, "/console/board")

    view |> element("#view-board") |> render_click()

    assert_patch(view, "/console/board?view=board")
    assert has_element?(view, "#column-blocked #task-1")
    assert has_element?(view, "#column-done #task-2")
    assert has_element?(view, "#column-waiting #task-3")
    refute has_element?(view, "#column-running [id^=task-]")

    assert {:error, {:live_redirect, %{to: "/console/board/2"}}} =
             view |> element("#task-2 a") |> render_click()
  end

  test "search narrows by text, kind and tool status, and hits link to the task", %{conn: conn} do
    import!(payload())
    {:ok, view, _html} = live(conn, "/console/board")

    search(view, %{"q" => "RAN TESTS"})
    assert_patch(view, "/console/board?q=RAN+TESTS")
    assert has_element?(view, "#hit-4")
    assert has_element?(view, "#search-total", "Showing 1 of 1")

    search(view, %{"q" => "ran tests", "kind" => "note"})
    assert has_element?(view, "#search-total", "Showing 0 of 0")

    search(view, %{"q" => "ran tests", "kind" => "tool_call", "tool" => "error"})
    refute has_element?(view, "#hit-4")

    search(view, %{"q" => "ran tests", "kind" => "tool_call", "tool" => "ok"})

    assert {:error, {:live_redirect, %{to: "/console/board/1"}}} =
             view |> element("#hit-4 a") |> render_click()
  end

  test "an unusable search says so instead of failing", %{conn: conn} do
    import!(payload())
    long = String.duplicate("a", 301)
    {:ok, view, _html} = live(conn, "/console/board?q=#{long}")

    assert has_element?(view, "#search-invalid")
    assert has_element?(view, "#mirror-stamp")
  end

  test "the list renders at most 500 tasks and says how many there are", %{conn: conn} do
    import!(export(Enum.map(1..501, &task/1), [], []))
    {:ok, view, html} = live(conn, "/console/board")

    assert html =~ "Showing first 500 of 501 tasks."
    # Equal activity sorts by id descending, so the oldest task is cut.
    assert has_element?(view, "#task-2")
    refute has_element?(view, "#task-1")
  end

  test "list, board and search each show the mirror stamp", %{conn: conn} do
    paths = ["/console/board", "/console/board?view=board", "/console/board?q=ran"]

    for path <- paths do
      {:ok, view, _html} = live(conn, path)
      assert stamp(view) =~ "Never mirrored"
    end

    import!(payload())

    for path <- paths do
      {:ok, view, _html} = live(conn, path)
      assert stamp(view) =~ ~r/Last mirrored #{Regex.escape(mirrored_at())} \(\d+m ago\)/
    end
  end

  test "a mirror POST updates an open view and its stamp; a bare notice does not", %{
    conn: conn
  } do
    import!(payload())
    first = mirrored_at()
    {:ok, view, _html} = live(conn, "/console/board")

    :ok = Phoenix.PubSub.broadcast(CosmoHost.PubSub, "board", {:board, :task, :created, 1})
    assert stamp(view) =~ first

    newer =
      export([task(1, %{"title" => "Renamed by the mirror"})], [], [], "2027-01-01T00:00:00Z")

    # Stamps have millisecond precision.
    Process.sleep(2)

    build_conn()
    |> put_req_header("authorization", "Bearer " <> @connector)
    |> put_req_header("content-type", "application/octet-stream")
    |> post("/connector/board/mirror", Jason.encode!(newer))
    |> json_response(200)

    assert render(view) =~ "Renamed by the mirror"
    assert mirrored_at() != first
    assert stamp(view) =~ mirrored_at()
  end

  # Serves one task and fails every read of `board_mirror`.
  defmodule NoMirrorTable do
    @moduledoc false
    def enabled?, do: true
    def esc(value), do: value
    def exec(_sql), do: :ok

    def query(sql) do
      cond do
        sql =~ "board_mirror" ->
          {:error, "Unknown table 'board_mirror'"}

        sql =~ "FROM board_tasks WHERE id > -1 " ->
          at = "2026-12-01T00:00:00Z"

          {:ok, [[1, "Old data", "p", nil, nil, nil, nil, nil, nil, nil, nil, at, at]]}

        true ->
          {:ok, []}
      end
    end
  end

  test "a failing mirror read says never mirrored and still shows the tasks", %{conn: conn} do
    Application.put_env(:cosmo_host, Board.Ledger, plane: NoMirrorTable)

    {:ok, view, html} = live(conn, "/console/board")

    assert stamp(view) =~ "Never mirrored"
    assert has_element?(view, "#task-1", "Old data")
    refute html =~ "Board unavailable"
  end

  defmodule NoTables do
    @moduledoc false
    def enabled?, do: true
    def query(_sql), do: {:error, "error: \n  --> SQL:1:202\nUnknown table 'board_tasks'"}
    def exec(_sql), do: {:error, "Unknown table 'board_tasks'"}
    def esc(value), do: value
  end

  test "before the first import the page says so", %{conn: conn} do
    Application.put_env(:cosmo_host, Board.Ledger, plane: NoTables)

    {:ok, _view, html} = live(conn, "/console/board")

    assert html =~ "nothing imported yet"
    refute html =~ "SQL:1:202"
  end

  test "the board needs the operator", %{conn: _conn} do
    assert build_conn() |> get("/console/board") |> response(401)
  end
end
