defmodule CosmoHostWeb.BoardDetailLiveTest do
  @moduledoc "The read-only task page: thread, call tree, chain, stamp, live reload."
  use CosmoHostWeb.ConnCase, async: false

  import CosmoHost.BoardFixture
  import Phoenix.LiveViewTest

  alias CosmoHost.Board
  alias CosmoHost.Board.Flow

  @token "test-board-token-not-a-real-secret"

  setup %{conn: conn} do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-board-detail-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)
    previous = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, previous)
      File.rm(path)
    end)

    Board.Ledger.reset_memory()
    auth = Plug.BasicAuth.encode_basic_auth("operator", @token)
    %{conn: put_req_header(conn, "authorization", auth)}
  end

  defp import!(payload), do: assert({:ok, _} = Board.import_payload(payload))

  # A later export with task 1 and one thread entry per body.
  defp thread(bodies, exported_at \\ at()) do
    entries = for {body, id} <- Enum.with_index(bodies, 1), do: entry(id, 1, "note", body)
    export([task(1)], [], entries, exported_at)
  end

  test "a task page renders its thread, receipts, chain verdict and stamp", %{conn: conn} do
    import!(payload())

    {:ok, view, html} = live(conn, "/console/board/1")

    assert html =~ "Task 1"
    assert has_element?(view, "#entry-2", "n")
    assert has_element?(view, "#entry-4", "receipt")
    refute has_element?(view, "#entry-2", "receipt")
    assert has_element?(view, "#chain-verdict", "Chain verified")
    assert has_element?(view, "#mirror-stamp", "Last mirrored")
    refute has_element?(view, "form")
  end

  test "calls group by wave then session, with the pre-wave group first", %{conn: conn} do
    call = fn id, session, status ->
      entry(id, 1, "tool_call", "call #{id}", %{
        "toolName" => "bash",
        "toolStatus" => status,
        "sessionId" => session
      })
    end

    entries = [
      call.(1, nil, "ok"),
      entry(2, 1, "status", "Wave 1 — W1 [#7]: pending → running"),
      call.(3, "a", "error"),
      call.(4, "b", "ok")
    ]

    import!(export([task(1)], [wave(7, 1, 1, "running")], entries))

    {:ok, view, _html} = live(conn, "/console/board/1")

    assert has_element?(view, "#group-0", "Pre-wave")
    assert has_element?(view, "#group-0", "Unattributed session")
    assert has_element?(view, "#call-0-1")
    assert has_element?(view, "#group-1", "Wave 1 — W1")
    assert has_element?(view, "#group-1", "2 calls, 1 failed")
    assert has_element?(view, "#group-1", "Session a")
    assert has_element?(view, "#call-1-3")
    assert has_element?(view, "#call-1-4")
    refute has_element?(view, "#call-0-3")
  end

  test "the back link is a live redirect to the list", %{conn: conn} do
    import!(thread(["x"]))
    {:ok, view, _html} = live(conn, "/console/board/1")

    assert {:error, {:live_redirect, %{to: "/console/board"}}} =
             view |> element("#back-to-board") |> render_click()
  end

  test "only a notice for this task or a finished import reloads", %{conn: conn} do
    import!(thread(["first"]))
    {:ok, view, _html} = live(conn, "/console/board/1")

    import!(thread(["first", "second"], "2026-12-02T00:00:00Z"))
    Flow.publish(:entry, :appended, 2)
    refute render(view) =~ "second"

    Flow.publish(:entry, :appended, 1)
    assert has_element?(view, "#entry-2", "second")

    import!(thread(["first", "second", "third"], "2026-12-03T00:00:00Z"))
    Flow.publish(:mirror, :imported, nil)
    assert has_element?(view, "#entry-3", "third")
  end

  test "imported markup is escaped", %{conn: conn} do
    import!(thread(["<script>alert(1)</script>"]))

    {:ok, _view, html} = live(conn, "/console/board/1")

    assert html =~ "&lt;script&gt;alert(1)"
    refute html =~ "<script>alert(1)"
  end

  test "the display cap states what is hidden", %{conn: conn} do
    import!(thread(for n <- 1..203, do: "entry #{n}"))

    {:ok, view, _html} = live(conn, "/console/board/1")

    assert has_element?(
             view,
             "#entries-hidden",
             "latest 200 of 203 thread entries; 3 earlier hidden"
           )

    assert has_element?(view, "#entry-203")
    assert has_element?(view, "#entry-4")
    refute has_element?(view, "#entry-3")
  end

  test "the call cap keeps the newest calls across groups", %{conn: conn} do
    call = &entry(&1, 1, "tool_call", "call #{&1}", %{"toolName" => "bash"})

    entries =
      Enum.map(1..150, call) ++
        [entry(151, 1, "status", "Wave 1 — W1 [#7]: pending → running")] ++
        Enum.map(152..204, call)

    import!(export([task(1)], [wave(7, 1, 1, "running")], entries))

    {:ok, view, _html} = live(conn, "/console/board/1")

    assert has_element?(view, "#calls-hidden", "3 calls hidden")
    assert has_element?(view, "#group-0", "150 calls")
    refute has_element?(view, "#call-0-3")
    assert has_element?(view, "#call-0-4")
    assert has_element?(view, "#call-1-204")
  end

  test "an unknown task says so", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/console/board/99")

    assert html =~ "no such task"
  end

  test "an unauthenticated request is 401" do
    assert build_conn() |> get("/console/board/1") |> response(401)
  end
end
