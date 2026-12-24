defmodule CosmoHostWeb.BoardLiveTest do
  @moduledoc "The read-only board renders a mirrored task and its thread."
  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Board

  @token "test-board-token-not-a-real-secret"
  @at "2026-12-01T00:00:00Z"

  setup %{conn: conn} do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-board-#{System.unique_integer([:positive])}"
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

  test "a task page renders its thread", %{conn: conn} do
    task = %{
      "id" => 1,
      "title" => "Migrate the board",
      "prompt" => "do it",
      "upliftedPrompt" => nil,
      "statusOverride" => nil,
      "slaLimitMinutes" => nil,
      "chainHeadHash" => nil,
      "chainHeadEntryId" => nil,
      "chainGenesisEntryId" => nil,
      "chainCheckpoint" => nil,
      "trackerSync" => nil,
      "createdAt" => @at,
      "updatedAt" => @at
    }

    entry = %{
      "id" => 1,
      "taskId" => 1,
      "kind" => "note",
      "author" => "agent",
      "body" => "first thread entry",
      "toolName" => nil,
      "toolStatus" => nil,
      "callSummary" => nil,
      "seat" => nil,
      "sessionId" => nil,
      "model" => nil,
      "startedAt" => nil,
      "completedAt" => nil,
      "durationMs" => nil,
      "heartbeatAt" => nil,
      "prevHash" => nil,
      "entryHash" => nil,
      "createdAt" => @at
    }

    payload = %{"exportedAt" => @at, "tasks" => [task], "waves" => [], "entries" => [entry]}
    assert {:ok, _} = Board.import_payload(payload)

    {:ok, _view, html} = live(conn, "/console/board/1")

    assert html =~ "Migrate the board"
    assert html =~ "first thread entry"
  end

  defmodule NoTables do
    @moduledoc false
    def enabled?, do: true
    def query(_sql), do: {:error, "error: \n  --> SQL:1:202\nUnknown table 'board_tasks'"}
    def exec(_sql), do: {:error, "Unknown table 'board_tasks'"}
    def esc(value), do: value
  end

  test "before the first import the page says so", %{conn: conn} do
    previous = Application.get_env(:cosmo_host, CosmoHost.Board.Ledger, [])
    Application.put_env(:cosmo_host, CosmoHost.Board.Ledger, plane: NoTables)
    on_exit(fn -> Application.put_env(:cosmo_host, CosmoHost.Board.Ledger, previous) end)

    {:ok, _view, html} = live(conn, "/console/board")

    assert html =~ "nothing imported yet"
    refute html =~ "SQL:1:202"
  end
end
