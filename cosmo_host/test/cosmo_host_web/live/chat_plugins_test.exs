defmodule CosmoHostWeb.ChatPluginsTest do
  @moduledoc "The chat's Customize view: what it lists and what its switches persist."
  # The operator token path, the chat store and the plugin dirs are Application env.
  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Chat

  @token "test-chat-token-not-a-real-secret"
  @chat_id "agt-0123456789abcdef"
  @plugin "dir:demo-kit"

  setup %{conn: conn} do
    root = Path.join(System.tmp_dir!(), "cosmo-chat-ui-#{System.unique_integer([:positive])}")
    plugins = Path.join(root, "plugins")
    demo = Path.join(plugins, "demo-kit")

    write!(
      demo,
      ".claude-plugin/plugin.json",
      ~s({"name":"demo-kit","description":"Demo things"})
    )

    write!(demo, "skills/tidy/SKILL.md", """
    ---
    name: tidy
    description: Tidy the workspace
    ---
    Tidy it.
    """)

    write!(demo, "commands/greet.md", """
    ---
    description: Greet someone
    ---
    Say hello to $ARGUMENTS.
    """)

    write!(demo, ".mcp.json", ~s({"mcpServers":{"demo-unconfigured":{"command":"true"}}}))

    token_path = write!(root, "operator-token", @token <> "\n")
    File.chmod!(token_path, 0o600)

    keys = [CosmoHost.OperatorSurface, :chat_dir, :chat_plugin_dirs]
    previous = Map.new(keys, &{&1, Application.fetch_env(:cosmo_host, &1)})
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: token_path)
    Application.put_env(:cosmo_host, :chat_dir, Path.join(root, "chats"))
    Application.put_env(:cosmo_host, :chat_plugin_dirs, [plugins])

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:cosmo_host, key, value)
        {key, :error} -> Application.delete_env(:cosmo_host, key)
      end)

      File.rm_rf!(root)
    end)

    auth = Plug.BasicAuth.encode_basic_auth("operator", @token)
    %{conn: put_req_header(conn, "authorization", auth)}
  end

  defp write!(root, relative, contents) do
    path = Path.join(root, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    path
  end

  defp card(rest \\ ""), do: ~s(article[data-plugin="#{@plugin}"] #{rest})
  defp switch(event), do: card(~s(button[phx-click="#{event}"]))
  defp click(view, event), do: view |> element(switch(event)) |> render_click()

  test "lists a plugin with its tokens and MCP state, and filters", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/plugins")

    html = view |> element(card()) |> render()
    assert html =~ "/demo-kit:tidy"
    assert html =~ "/demo-kit:greet"
    assert html =~ "demo-unconfigured"
    assert html =~ "not configured"
    # No chat, so no per-chat switch.
    refute has_element?(view, switch("toggle_chat"))

    view |> form("#cc-plugin-filter", %{"q" => "no-such-plugin"}) |> render_change()
    refute has_element?(view, card())

    view |> form("#cc-plugin-filter", %{"q" => "DEMO"}) |> render_change()
    assert has_element?(view, card())
  end

  test "the default switch persists", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/plugins")
    assert has_element?(view, switch("toggle_default") <> ~s([aria-checked="true"]))

    click(view, "toggle_default")

    assert %{@plugin => false} = Chat.plugin_defaults()
    assert has_element?(view, switch("toggle_default") <> ~s([aria-checked="false"]))
  end

  test "the per-chat switch persists and reset removes the override", %{conn: conn} do
    {:ok, _chat} = Chat.create(@chat_id)
    {:ok, view, _html} = live(conn, "/console/chat/plugins?chat=#{@chat_id}")
    refute has_element?(view, switch("reset_chat"))

    click(view, "toggle_chat")

    assert {:ok, %{plugins: %{@plugin => false}}} = Chat.get(@chat_id)
    assert Chat.plugin_defaults() == %{}

    click(view, "reset_chat")

    assert {:ok, %{plugins: overrides}} = Chat.get(@chat_id)
    assert overrides == %{}
    assert has_element?(view, switch("toggle_chat") <> ~s([aria-checked="true"]))
  end

  test "a switch writes the value asked for, not the opposite of the stored one", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/plugins")
    target = with_target(view, "#cc-plugins")
    params = %{"plugin" => @plugin, "enabled" => "false"}

    render_click(target, "toggle_default", params)
    render_click(target, "toggle_default", params)

    assert %{@plugin => false} = Chat.plugin_defaults()
  end

  test "another tab's toggle shows in an open view", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/plugins")

    :ok = Chat.set_plugin_default(@plugin, false)
    # The store's message is handled first; this render takes in the update it sends.
    render(view)

    assert has_element?(view, switch("toggle_default") <> ~s([aria-checked="false"]))
  end

  test "a per-chat toggle without a chat is ignored", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/console/chat/plugins")
    target = with_target(view, "#cc-plugins")

    render_click(target, "toggle_chat", %{"plugin" => @plugin, "enabled" => "false"})
    render_click(target, "reset_chat", %{"plugin" => @plugin})

    assert has_element?(view, card())
  end

  test "shows the tokens the composer accepts", %{conn: conn} do
    [plugins] = Application.fetch_env!(:cosmo_host, :chat_plugin_dirs)
    write!(plugins, "mine/.claude-plugin/plugin.json", ~s({"name":"core"}))
    write!(plugins, "mine/commands/hi.md", "Hi.\n")

    {:ok, view, _html} = live(conn, "/console/chat/plugins")

    assert view |> element(~s(article[data-plugin="dir:mine"])) |> render() =~ "/core-mine:hi"
  end
end
