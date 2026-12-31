defmodule CosmoHostWeb.ChatTasksLiveTest do
  @moduledoc "The chat Tasks surface and Continuum panel wired into ChatLive."
  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHostWeb.ChatComponents

  @moduletag :capture_log

  @token "test-chat-tasks-live-token-not-a-real-secret"

  setup %{conn: conn} do
    root =
      Path.join(
        System.tmp_dir!(),
        "cosmo-chat-tasks-live-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)
    token_path = Path.join(root, "operator-token")
    File.write!(token_path, @token <> "\n")
    File.chmod!(token_path, 0o600)

    previous_auth = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    previous_chat_dir = Application.get_env(:cosmo_host, :chat_dir)
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: token_path)
    Application.put_env(:cosmo_host, :chat_dir, Path.join(root, "chats"))

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, previous_auth)

      case previous_chat_dir do
        nil -> Application.delete_env(:cosmo_host, :chat_dir)
        value -> Application.put_env(:cosmo_host, :chat_dir, value)
      end

      File.rm_rf!(root)
    end)

    auth = Plug.BasicAuth.encode_basic_auth("operator", @token)
    %{conn: put_req_header(conn, "authorization", auth)}
  end

  test "task list renders the form and reports the disabled ledger", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/tasks")

    assert has_element?(view, "#cc-tasks h1", "Tasks")
    assert has_element?(view, "#cc-task-form button[type=submit]", "Start task")
    assert view |> element(".cc-task-error") |> render() =~ "tasks unavailable"
  end

  test "an empty task prompt is refused before dispatching", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/tasks")

    html =
      view
      |> form("#cc-task-form", %{"task" => "   ", "seat" => "ember"})
      |> render_submit()

    assert html =~ "Write what Muse should do first."
    refute html =~ "Sending to Muse"
  end

  test "an unknown task id redirects to the tasks list with a flash error", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/console/chat/tasks", flash: flash}}} =
             live(conn, "/console/chat/tasks/dsp-unknown")

    assert flash["error"] =~ "task not found"
  end

  test "the new chat page has no continuum panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat")

    assert has_element?(view, "#cc-transcript")
    refute has_element?(view, ".cc-continuum")
  end

  test "the chat page renders connected and settles its session scan", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat")

    assert has_element?(view, "#cc-sidebar")
    assert has_element?(view, "#cc-transcript")
    assert has_element?(view, "#cc-composer")
    assert has_element?(view, "#cc-input")
    refute render(view) =~ "phx-server-error"
  end

  test "tasks_index renders a task title, status and link" do
    task = %{
      "id" => "dsp-abc123",
      "title" => "Wire the panel",
      "status" => "RUNNING",
      "stage" => "execute",
      "seat" => "ember",
      "claimed_by" => "seat-1",
      "caller" => "operator",
      "created_at" => "2026-12-31T10:00:00+11:00",
      "updated_at" => "2026-12-31T10:05:00+11:00",
      "completed_at" => nil,
      "summary" => "",
      "in_flight" => true
    }

    html =
      render_component(&ChatComponents.tasks_index/1, %{
        tasks: [task],
        tasks_error: nil,
        seats: ["ember"],
        task_error: nil,
        task_pending: false,
        now: DateTime.utc_now()
      })
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(html, ".cc-task-title") |> LazyHTML.text() == "Wire the panel"
    assert LazyHTML.query(html, ".cc-task-meta") |> LazyHTML.text() =~ "RUNNING"

    assert LazyHTML.query(html, ".cc-task-link") |> LazyHTML.attribute("href") ==
             ["/console/chat/tasks/dsp-abc123"]

    assert LazyHTML.query(html, "#task-dsp-abc123") |> Enum.count() == 1
  end

  test "continuum_panel renders node, flow and event" do
    transition = %{
      "node_id" => "agent-agt-1/turn-1",
      "seq" => 1,
      "from" => "QUEUED",
      "to" => "RUNNING",
      "event" => "execute",
      "at" => "2026-12-31T10:01:00+11:00",
      "note" => ""
    }

    html =
      render_component(&ChatComponents.continuum_panel/1, transitions: [transition])
      |> LazyHTML.from_fragment()

    assert LazyHTML.query(html, ".cc-continuum-node") |> LazyHTML.text() =~ "agent-agt-1/turn-1"
    assert LazyHTML.query(html, ".cc-continuum-flow") |> LazyHTML.text() =~ "QUEUED → RUNNING"
    assert LazyHTML.query(html, ".cc-continuum-event") |> LazyHTML.text() == "execute"
    assert LazyHTML.query(html, ".cc-continuum-count") |> LazyHTML.text() =~ "1 transitions"
  end
end
