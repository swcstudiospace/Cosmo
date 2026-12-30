defmodule CosmoHostWeb.ChatLiveTest do
  @moduledoc "The console chat over the agent engine: chats, commands, approvals and questions."
  # The operator token, the provider, the tools and the chat store are Application env.
  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Goals, Journal, Warden}
  alias CosmoHost.Chat

  @moduletag :capture_log

  @token "test-chat-live-token-not-a-real-secret"
  @hostile "<script>alert(1)</script> <img src=x onerror=alert(2)>"

  defmodule Model do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    # Asks for the gated tool on "use tool", puts a question on "ask me", and
    # echoes the input otherwise.
    @impl true
    def request(request, reply_to, ref) do
      send(reply_to, {:agent_model, ref, {:ok, response(request)}})
      :ok
    end

    defp response(%{messages: messages}) do
      case List.last(messages) do
        %{role: "user", content: "use tool" <> _} ->
          calls([%{id: "call-1", name: "probe", args: %{}}])

        %{role: "user", content: "ask me" <> _} ->
          args = %{"question" => "Which color?", "choices" => ["red", "blue"]}
          calls([%{id: "call-q", name: "ask_operator", args: args}])

        %{content: content} ->
          reply("echo: " <> content)
      end
    end

    defp response(_planning), do: reply("done")

    defp calls(calls), do: %{stop: "tool_use", text: nil, calls: calls, usage: nil}
    defp reply(text), do: %{stop: "end", text: text, calls: [], usage: nil}
  end

  # Prepares what holds a "#" by appending its subject; "boom" takes the session down.
  defmodule Marking do
    @moduledoc false

    def needed?(content) do
      if content == "boom", do: raise("boom")
      String.contains?(content, "#")
    end

    def run(content, _provider, opts),
      do: {content <> "\n\nprepared for: " <> opts[:subject], nil}
  end

  setup %{conn: conn} do
    root =
      Path.join(
        System.tmp_dir!(),
        "cosmo-chat-live-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    plugins = Path.join(root, "plugins")

    write!(
      plugins,
      "demo-kit/.claude-plugin/plugin.json",
      ~s({"name":"demo-kit","description":"Demo things"})
    )

    write!(plugins, "demo-kit/commands/greet.md", """
    ---
    description: Greet someone
    ---
    Say hello to $ARGUMENTS.
    """)

    token_path = write!(root, "operator-token", @token <> "\n")
    File.chmod!(token_path, 0o600)
    test = self()

    probe = %{
      name: "probe",
      class: "external",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "test probe",
      schema: %{"type" => "object"},
      timeout_ms: 1_000,
      run: fn _args, _ctx ->
        send(test, :probed)
        {:ok, "probed"}
      end
    }

    on_exit(fn -> File.rm_rf!(root) end)
    put_env(CosmoHost.OperatorSurface, token_path: token_path)
    put_env(:agent_provider, Model)
    put_env(:agent_tools, [probe | CosmoHost.Agent.Tools.Ask.tools()])
    put_env(:chat_dir, Path.join(root, "chats"))
    put_env(:chat_plugin_dirs, [plugins])

    # Registered last, so run first: no session outlives the environment it reads.
    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    Agent.subscribe_turns()
    auth = Plug.BasicAuth.encode_basic_auth("operator", @token)
    %{conn: put_req_header(conn, "authorization", auth), anonymous: conn, root: root}
  end

  # A small workspace choice with a file to read, attach and mention.
  defp workspace!(root) do
    ws = Path.join(root, "ws-#{System.unique_integer([:positive])}")
    write!(ws, "lib/hello.ex", "defmodule Hello do\n  def hi, do: :ok\nend\n")
    write!(ws, "docs/readme.txt", "hello world\n")
    write!(ws, ".git/HEAD", "ref: refs/heads/main\n")
    put_env(:agent_workspaces, [ws])
    ws
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, key, value)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  defp write!(root, relative, contents) do
    path = Path.join(root, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    path
  end

  defp send_message(view, content) do
    view |> form("#cc-composer", %{"content" => content}) |> render_submit()
  end

  # The view reads coalesced events a moment later; this has it read them now.
  defp sync(view) do
    send(view.pid, :reload)
    render(view)
  end

  defp turn_over(view, id) do
    assert_receive {:agent_turn, ^id, _summary}, 2_000
    sync(view)
  end

  defp start_chat(conn, content) do
    {:ok, view, _html} = live(conn, ~p"/console/chat")
    send_message(view, content)
    "/console/chat/" <> id = assert_patch(view)
    turn_over(view, id)
    {view, id}
  end

  defp type(view, content),
    do: view |> form("#cc-composer", %{"content" => content}) |> render_change()

  defp records(id) do
    {:ok, records} = Journal.default().load(id)
    records
  end

  defp give_up(view, id) do
    :ok = DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, Agent.whereis(id))

    :ok = Warden.record(Journal.default(), id, "gave_up", %{"reason" => "crashed too often"})
    sync(view)
  end

  test "a given-up chat is resumed from the chat", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")
    refute has_element?(view, ~s(button[phx-click="resume"]))

    give_up(view, id)
    view |> element(~s(button[phx-click="resume"])) |> render_click()

    refute has_element?(view, ~s(button[phx-click="resume"]))
    refute has_element?(view, "#cc-input[disabled]")
    refute Warden.gave_up?(records(id))
  end

  test "a command is prepared by what was typed, not by its instructions", %{conn: conn} do
    put_env(:agent_preparation, Marking)
    dir = hd(Application.fetch_env!(:cosmo_host, :chat_plugin_dirs))
    write!(dir, "demo-kit/commands/sha.md", "Look at #SHA for $ARGUMENTS.\n")

    {view, id} = start_chat(conn, "/sha the tree")
    refute render(view) =~ "prepared for:"

    send_message(view, "/sha #words")
    turn_over(view, id)

    assert {:ok, entries} = Agent.transcript(id)
    assert [_, second] = for(%{"kind" => "input", "content" => content} <- entries, do: content)
    assert String.ends_with?(second, "prepared for: /sha #words")
  end

  test "an unsent draft stays with its chat", %{conn: conn} do
    {view, first} = start_chat(conn, "alpha")
    type(view, "/delete confirm")

    view |> element("a.cc-nav-item", "New chat") |> render_click()
    assert_push_event(view, "composer:set", %{content: ""})
    refute has_element?(view, "#cc-input", "/delete confirm")
    type(view, "for later")

    view |> element("#chat-#{first} a.cc-chat-link") |> render_click()
    assert_push_event(view, "composer:set", %{content: "/delete confirm"})
    assert has_element?(view, "#cc-input", "/delete confirm")

    view |> element("a.cc-nav-item", "New chat") |> render_click()
    assert_push_event(view, "composer:set", %{content: "for later"})
  end

  test "a refused first message stays in the composer of its chat", %{conn: conn} do
    put_env(:agent_preparation, Marking)
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    assert send_message(view, "boom") =~ "send failed"
    "/console/chat/" <> _id = assert_patch(view)

    assert_push_event(view, "composer:set", %{content: "boom"})
    assert has_element?(view, "#cc-input", "boom")
  end

  test "deleting an idle chat halts its session", %{conn: conn} do
    {view, id} = start_chat(conn, "a chat to drop")

    view |> element(~s(#chat-#{id} button[phx-click="delete"])) |> render_click()

    assert Warden.halted?(records(id))
  end

  test "a session that is no chat shows as a task and a delete halts and hides it", %{conn: conn} do
    {:ok, other} = Agent.open_session(owner: "operator", title: "muse task")
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    assert has_element?(view, "#chat-#{other} .cc-chat-title", "muse task")

    view |> element(~s(#chat-#{other} button[phx-click="delete"])) |> render_click()

    assert Warden.halted?(records(other))
    assert MapSet.member?(Chat.hidden(), other)
    assert Chat.get(other) == {:error, :not_found}
    refute has_element?(view, "#chat-#{other}")

    {:ok, again, _html} = live(conn, ~p"/console/chat")
    refute has_element?(again, "#chat-#{other}")
  end

  test "a session opened outside the chat UI is listed with its dot and opens", %{conn: conn} do
    {:ok, id} = Agent.open_session(owner: "operator", title: "muse task")
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    assert has_element?(view, "#chat-#{id} .cc-chat-title", "muse task")
    assert has_element?(view, "#chat-#{id} .cc-dot")

    {:ok, open_view, _html} = live(conn, ~p"/console/chat/#{id}")

    assert has_element?(open_view, "#cc-transcript")
    assert has_element?(open_view, "#chat-#{id}.cc-chat-active", "muse task")
    refute render(open_view) =~ "chat not found"
    assert Chat.get(id) == {:error, :not_found}
  end

  test "rename and pin materialise a chat record for an outside session", %{conn: conn} do
    {:ok, id} = Agent.open_session(owner: "operator", title: "muse task")
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    view |> element(~s(#chat-#{id} button[phx-click="pin"])) |> render_click()
    assert {:ok, %{pinned: true, title: "muse task"}} = Chat.get(id)
    assert has_element?(view, ".cc-group-title", "Pinned")

    view |> element(~s(#chat-#{id} button[phx-click="rename_start"])) |> render_click()
    view |> form("#chat-#{id} form.cc-rename", %{"title" => "Renamed task"}) |> render_submit()
    assert {:ok, %{pinned: true, title: "Renamed task"}} = Chat.get(id)
    assert has_element?(view, "#chat-#{id} .cc-chat-title", "Renamed task")
  end

  test "the static render reads no status for the sidebar", %{conn: conn} do
    {_view, id} = start_chat(conn, "hello")

    assert conn |> get(~p"/console/chat") |> html_response(200) =~ "cc-dot-new"

    {:ok, view, _html} = live(conn, ~p"/console/chat")
    assert has_element?(view, "#chat-#{id} .cc-dot-idle")
  end

  test "statuses are read for the named sessions only", %{conn: conn} do
    {_view, id} = start_chat(conn, "hello")
    {:ok, _other} = Agent.open_session(owner: "operator")

    assert {[%{"id" => ^id}], _stopped} = Agent.statuses_cached([id, "agt-0000000000000000"], %{})
  end

  test "navigation and another tab's toggle refresh the composer's commands", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    dir = hd(Application.fetch_env!(:cosmo_host, :chat_plugin_dirs))
    write!(dir, "demo-kit/commands/wave.md", "Wave.\n")
    view |> element("a.cc-nav-item", "New chat") |> render_click()
    type(view, "/wav")
    assert has_element?(view, ~s(#cc-slash button[data-cc-command="/wave "]))

    :ok = Chat.set_plugin_default("dir:demo-kit", false)
    type(view, "/wave")
    refute has_element?(view, ~s(#cc-slash button[data-cc-command="/wave "]))
  end

  test "transcript elements are not shared between chats", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")

    assert has_element?(view, ~s(#cc-items [id^="item-#{id}-"]))
  end

  test "only a change of the provider select switches the provider", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")
    params = %{"content" => "typing", "provider" => "grokbot"}

    render_change(view, "compose", params)
    assert {:ok, %{"provider" => nil}} = Agent.status(id)

    render_change(view, "compose", Map.put(params, "_target", ["provider"]))
    assert {:ok, %{"provider" => "grokbot"}} = Agent.status(id)
  end

  test "a failed provider switch sends nothing", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")
    give_up(view, id)

    html = render_submit(view, "send", %{"content" => "again", "provider" => "grokbot"})

    assert html =~ "switch provider failed"
    refute html =~ "send failed"
    refute has_element?(view, ".cc-msg-pending")
  end

  test "the chat needs the operator", %{anonymous: conn} do
    assert conn |> get(~p"/console/chat") |> response(401)
    assert conn |> get(~p"/console/chat/plugins") |> response(401)
  end

  test "the first message creates the chat and shows the reply", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")
    assert has_element?(view, "main.cc-main-empty")
    assert Chat.list() == []

    send_message(view, "hello there")
    "/console/chat/" <> id = assert_patch(view)
    turn_over(view, id)

    assert [%{id: ^id, title: "hello there"}] = Chat.list()
    assert has_element?(view, "#cc-items .cc-msg-user", "hello there")
    assert has_element?(view, "#cc-items .cc-msg-assistant", "echo: hello there")
    assert has_element?(view, "#chat-#{id}.cc-chat-active", "hello there")
    refute has_element?(view, "main.cc-main-empty")
    refute has_element?(view, ".cc-msg-pending")
  end

  test "each chat keeps its own transcript", %{conn: conn} do
    {view, first} = start_chat(conn, "alpha message")

    view |> element("a.cc-nav-item", "New chat") |> render_click()
    assert_patch(view, ~p"/console/chat")
    refute has_element?(view, "#cc-items .cc-msg")

    send_message(view, "beta message")
    "/console/chat/" <> second = assert_patch(view)
    turn_over(view, second)

    assert first != second
    assert has_element?(view, "#cc-items .cc-msg-user", "beta message")
    refute has_element?(view, "#cc-items .cc-msg-user", "alpha message")

    view |> element("#chat-#{first} a.cc-chat-link") |> render_click()
    assert_patch(view, ~p"/console/chat/#{first}")
    assert has_element?(view, "#cc-items .cc-msg-user", "alpha message")
    refute has_element?(view, "#cc-items .cc-msg-user", "beta message")
  end

  test "rename, pin and delete change the stored chat", %{conn: conn} do
    {view, id} = start_chat(conn, "a chat to change")

    view |> element(~s(#chat-#{id} button[phx-click="rename_start"])) |> render_click()
    view |> form("#chat-#{id} form.cc-rename", %{"title" => "Renamed chat"}) |> render_submit()
    assert {:ok, %{title: "Renamed chat"}} = Chat.get(id)
    assert has_element?(view, "#chat-#{id} .cc-chat-title", "Renamed chat")

    view |> element(~s(#chat-#{id} button[phx-click="pin"])) |> render_click()
    assert {:ok, %{pinned: true}} = Chat.get(id)
    assert has_element?(view, ".cc-group-title", "Pinned")

    view |> element(~s(#chat-#{id} button[phx-click="delete"])) |> render_click()
    assert_patch(view, ~p"/console/chat")
    assert Chat.get(id) == {:error, :not_found}
    refute has_element?(view, "#chat-#{id}")
    refute has_element?(view, "#cc-items .cc-msg")
  end

  test "a slash command is suggested and sends the plugin's instructions", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    view |> form("#cc-composer", %{"content" => "/gre"}) |> render_change()
    assert has_element?(view, ~s(#cc-slash button[data-cc-command="/greet "]))

    send_message(view, "/greet the team")
    "/console/chat/" <> id = assert_patch(view)
    turn_over(view, id)

    assert has_element?(view, ".cc-msg-user .cc-command-token", "/greet")
    assert has_element?(view, ".cc-msg-user .cc-command-args", "the team")
    assert has_element?(view, ".cc-msg-user .cc-command-body", "Say hello to the team.")
    refute has_element?(view, "#cc-slash")
  end

  test "an unknown command is refused and starts no chat", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    assert send_message(view, "/nope now") =~ "Unknown command /nope"
    assert Chat.list() == []
  end

  test "an approval is answered from the chat", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")
    Agent.subscribe(id)

    send_message(view, "use tool")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000
    sync(view)

    view
    |> element(~s(.cc-approval button[phx-value-decision="approve"]))
    |> render_click()

    assert_receive :probed, 2_000
    turn_over(view, id)
    refute has_element?(view, ".cc-approval")
    assert has_element?(view, "details.cc-tool-ok .cc-tool-name", "probe")
  end

  test "a question is answered by choosing", %{conn: conn} do
    {view, id} = start_chat(conn, "ask me something")
    assert has_element?(view, ".cc-question", "Which color?")

    view |> element(~s(.cc-question button[phx-value-answer="red"])) |> render_click()
    turn_over(view, id)

    refute has_element?(view, ".cc-question")
    assert {:ok, %{"questions" => []}} = Agent.status(id)
  end

  test "an unknown or invalid chat id goes back to a new chat", %{conn: conn} do
    for id <- ["agt-0000000000000000", "not-a-chat"] do
      assert {:error, {:live_redirect, %{to: "/console/chat", flash: flash}}} =
               live(conn, "/console/chat/#{id}")

      assert flash["error"] == "chat not found"
    end
  end

  test "a hostile message is shown as text", %{conn: conn} do
    {view, _id} = start_chat(conn, @hostile)
    html = render(view)

    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert"
    refute html =~ "<img src=x"
  end

  test "set_mode switches a new chat between plan and execute", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    render_click(view, "set_mode", %{"mode" => "plan"})
    assert has_element?(view, ~s([data-cc-mode-toggle][aria-pressed="true"]), "Plan mode")

    render_click(view, "set_mode", %{"mode" => "execute"})
    assert has_element?(view, ~s([data-cc-mode-toggle][aria-pressed="false"]), "Execute")
  end

  test "import_claude event imports conversations from the configured directory", %{
    conn: conn,
    root: root
  } do
    dir = Path.join(root, "claude-projects")
    session = "live-import-#{System.unique_integer([:positive])}"

    contents =
      [
        %{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "Imported question"},
          "sessionId" => session,
          "cwd" => "/home/operator/code/cosmo",
          "timestamp" => "2026-01-02T12:00:00Z"
        },
        %{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "Imported answer"},
          "sessionId" => session,
          "cwd" => "/home/operator/code/cosmo",
          "timestamp" => "2026-01-02T12:00:01Z"
        }
      ]
      |> Enum.map(&(Jason.encode!(&1) <> "\n"))
      |> Enum.join()

    write!(dir, "proj/#{session}.jsonl", contents)
    put_env(:claude_projects_dir, dir)

    {:ok, view, _html} = live(conn, ~p"/console/chat")

    html = render_click(view, "import_claude", %{})
    assert html =~ "Imported 1 Claude Code conversation(s)"

    assert [%{id: id, title: "Imported question", project: "cosmo"}] = Chat.list()
    assert has_element?(view, "#chat-#{id} .cc-chat-title", "Imported question")

    again = render_click(view, "import_claude", %{})
    assert again =~ "No new Claude Code conversations to import"
  end

  test "import_muse event imports Muse conversations from the configured directory", %{
    conn: conn,
    root: root
  } do
    dir = Path.join(root, "muse-sessions")

    user =
      Jason.encode!(%{
        "sequence" => 1,
        "recorded_at" => 1_798_588_816_680_548,
        "payload_type" => "runtime.user_intent.accepted",
        "payload" => %{
          "refill_blocks" => [%{"kind" => "text", "text" => "Muse question"}]
        }
      })

    answer =
      Jason.encode!(%{
        "sequence" => 2,
        "recorded_at" => 1_798_588_830_611_103,
        "payload_type" => "runtime.session",
        "payload" => %{
          "kind" => "run",
          "event" => %{"kind" => "assistant_message_committed", "text" => "Muse answer"}
        }
      })

    frame =
      Jason.encode!(%{
        "retained_frame" => "frame-1",
        "children" => [
          %{"child_index" => 0, "record_json" => user},
          %{"child_index" => 1, "record_json" => answer}
        ]
      })

    write!(dir, "2026/01/02/7f6c2f0a-0000-4000-8000-000000000001/session.jsonl", frame <> "\n")
    put_env(:muse_sessions_dir, dir)

    {:ok, view, _html} = live(conn, ~p"/console/chat")

    html = render_click(view, "import_muse", %{})
    assert html =~ "Imported 1 Muse conversation(s)"

    assert [%{id: id, title: "Muse question"}] = Chat.list()
    assert has_element?(view, "#chat-#{id} .cc-chat-title", "Muse question")

    again = render_click(view, "import_muse", %{})
    assert again =~ "No new Muse conversations to import"
  end

  test "search filters the sidebar by title and content", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    send_message(view, "alpha topic")
    "/console/chat/" <> first = assert_patch(view)
    turn_over(view, first)

    view |> element("a.cc-nav-item", "New chat") |> render_click()
    assert_patch(view) == "/console/chat"
    send_message(view, "beta topic")
    "/console/chat/" <> second = assert_patch(view)
    turn_over(view, second)

    render_change(view, "search", %{"q" => "beta"})
    assert has_element?(view, "#chat-#{second}")
    refute has_element?(view, "#chat-#{first}")

    render_change(view, "search", %{"q" => ""})
    assert has_element?(view, "#chat-#{first}")
    assert has_element?(view, "#chat-#{second}")
  end

  test "withdraw removes a queued message from the chat", %{conn: conn} do
    {view, id} = start_chat(conn, "hello")
    Agent.subscribe(id)

    send_message(view, "use tool")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000
    sync(view)

    send_message(view, "queued words")
    assert has_element?(view, ".cc-msg-pending .cc-withdraw")

    view |> element(".cc-msg-pending .cc-withdraw") |> render_click()

    refute has_element?(view, ".cc-msg-pending")
    assert {:ok, %{"queued" => 0}} = Agent.status(id)
  end

  test "open_file shows a workspace file and close_file clears it", %{conn: conn, root: root} do
    workspace!(root)
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    render_click(view, "open_file", %{"path" => "lib/hello.ex"})
    assert has_element?(view, "#cc-file-panel")
    assert has_element?(view, "#cc-file-panel .cc-file-path", "lib/hello.ex")
    html = render(view)
    assert html =~ "Hello"
    refute html =~ "1|defmodule"

    render_click(view, "close_file", %{})
    refute has_element?(view, "#cc-file-panel")

    render_click(view, "open_file", %{"path" => "../secret"})
    refute has_element?(view, "#cc-file-panel")
    assert render(view) =~ "open file failed"
  end

  test "attachments are picked, removed and delivered in an envelope", %{conn: conn, root: root} do
    workspace!(root)
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    render_click(view, "attach_toggle", %{})
    assert has_element?(view, ~s(.cc-attach-option[phx-value-path="lib/hello.ex"]))

    render_click(view, "attach_add", %{"path" => "lib/hello.ex"})
    assert has_element?(view, ".cc-attach-chip", "lib/hello.ex")

    render_click(view, "attach_remove", %{"path" => "lib/hello.ex"})
    refute has_element?(view, ".cc-attach-chip", "lib/hello.ex")

    render_click(view, "attach_add", %{"path" => "lib/hello.ex"})
    send_message(view, "look at this")
    "/console/chat/" <> id = assert_patch(view)
    turn_over(view, id)

    assert {:ok, entries} = Agent.transcript(id)
    input = Enum.find(entries, &(&1["kind"] == "input"))
    assert input["content"] =~ "<cosmo_attachments>"
    assert input["content"] =~ ~s(<attachment path="lib/hello.ex">)
    assert input["content"] =~ "def hi, do: :ok"
    assert String.ends_with?(input["content"], "look at this")

    assert has_element?(view, "#cc-items .cc-msg-user .cc-att-chip", "lib/hello.ex")
    assert has_element?(view, "#cc-items .cc-msg-user .cc-bubble-text", "look at this")
    refute view |> element("#cc-items .cc-msg-user") |> render() =~ "cosmo_attachments"
  end

  test "mention pushes matching workspace files", %{conn: conn, root: root} do
    workspace!(root)
    {:ok, view, _html} = live(conn, ~p"/console/chat")

    render_hook(view, "mention", %{"query" => "hello"})

    assert_push_event(view, "mention:results", %{
      query: "hello",
      items: [%{path: "lib/hello.ex"}]
    })
  end

  test "the goal bar shows a standing goal and clears it", %{conn: conn} do
    {_view, id} = start_chat(conn, "hello")
    {:ok, _goal} = Goals.set(id, "finish the task")

    {:ok, view, _html} = live(conn, ~p"/console/chat/#{id}")
    assert has_element?(view, ".cc-goal .cc-goal-text", "finish the task")

    view |> element(~s(.cc-goal button[phx-click="clear_goal"])) |> render_click()

    refute has_element?(view, ".cc-goal")
    assert Goals.get(id) == {:error, :not_found}
  end

  test "the automations view renders schedules and goals", %{conn: conn} do
    {:ok, empty, _html} = live(conn, ~p"/console/chat/automations")
    assert has_element?(empty, ".cc-automations h2", "Automations")
    assert render(empty) =~ "No schedules yet."

    {_chat_view, id} = start_chat(conn, "scheduled chat")
    {:ok, auto, _html} = live(conn, ~p"/console/chat/automations")

    auto
    |> form("#cc-auto-schedule-form", %{
      "session_id" => id,
      "kind" => "every",
      "every_seconds" => "120",
      "prompt" => "check status"
    })
    |> render_submit()

    assert has_element?(auto, ".cc-auto-card", "check status")
    assert has_element?(auto, ".cc-auto-card .cc-badge", "active")

    auto
    |> element(~s(.cc-auto-card button[phx-click="delete"]))
    |> render_click()

    assert render(auto) =~ "No schedules yet."

    auto
    |> form("#cc-auto-goal-form", %{"session_id" => id, "goal" => "ship it"})
    |> render_submit()

    assert has_element?(auto, ".cc-auto-card", "ship it")

    auto
    |> element(~s(.cc-auto-card button[phx-click="clear_goal"]))
    |> render_click()

    assert render(auto) =~ "No goals set."
  end
end
