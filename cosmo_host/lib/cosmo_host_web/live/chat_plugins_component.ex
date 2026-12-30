defmodule CosmoHostWeb.ChatPluginsComponent do
  @moduledoc """
  The chat's "Customize" view: every installed plugin with what it carries
  (skills, commands, agents, MCP servers, hooks) and its enablement switches.
  A plugin has a global default and, when a chat is given, a per-chat override.
  Hooks are counted, never run. The parent passes the installed `plugins` and
  learns of a toggle from the chat store's `{:chats_changed}`.
  """

  use CosmoHostWeb, :live_component

  alias CosmoHost.Chat
  alias CosmoHost.Chat.Commands
  alias CosmoHost.Chat.Plugins

  @row_cap 100

  @impl true
  def mount(socket), do: {:ok, assign(socket, q: "", error: nil)}

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load()}

  @impl true
  def handle_event("filter", %{"q" => q}, socket) when is_binary(q),
    do: {:noreply, assign(socket, :q, q)}

  # A switch sends the value the operator asked for: what another tab wrote
  # meanwhile does not turn a "disable" into an "enable".
  def handle_event("toggle_default", %{"plugin" => id, "enabled" => enabled}, socket)
      when enabled in ["true", "false"] do
    toggle(socket, id, &Chat.set_plugin_default(&1.id, enabled == "true"))
  end

  def handle_event(
        "toggle_chat",
        %{"plugin" => id, "enabled" => enabled},
        %{assigns: %{overrides: %{}}} = socket
      )
      when enabled in ["true", "false"] do
    toggle(socket, id, &Chat.set_plugin(socket.assigns.chat_id, &1.id, enabled == "true"))
  end

  def handle_event("reset_chat", %{"plugin" => id}, %{assigns: %{overrides: %{}}} = socket) do
    toggle(socket, id, &Chat.set_plugin(socket.assigns.chat_id, &1.id, nil))
  end

  # A click in flight when the chat was deleted has nothing left to change.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Only ids from the loaded list are ever written.
  defp toggle(socket, id, write) do
    case Enum.find(socket.assigns.plugins, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      plugin ->
        error =
          case write.(plugin) do
            :ok -> nil
            {:ok, _chat} -> nil
            {:error, reason} -> "Could not save: #{inspect(reason)}"
          end

        {:noreply, socket |> assign(:error, error) |> load()}
    end
  end

  # `overrides` is nil without a stored chat: there is nothing to override.
  defp load(socket) do
    overrides =
      with id when is_binary(id) <- socket.assigns.chat_id,
           {:ok, chat} <- Chat.get(id) do
        chat.plugins
      else
        _ -> nil
      end

    defaults = Chat.plugin_defaults()
    enabled = Plugins.enabled(socket.assigns.plugins, defaults, overrides || %{})

    assign(socket, tokens: tokens(enabled), defaults: defaults, overrides: overrides)
  end

  # The namespaced tokens exactly as the composer offers them, by plugin and
  # entry. A slug depends on the other enabled plugins, so they are taken from
  # the catalog of all of them; a disabled plugin has none.
  defp tokens(enabled) do
    for %{kind: kind, token: token, ref: ref, plugin_id: id} <- Commands.catalog(enabled),
        kind != :builtin,
        String.contains?(token, ":"),
        reduce: %{} do
      tokens -> Map.update(tokens, id, %{{kind, ref} => token}, &Map.put(&1, {kind, ref}, token))
    end
  end

  defp visible(plugins, q) do
    case q |> String.trim() |> String.downcase() do
      "" ->
        plugins

      needle ->
        Enum.filter(plugins, fn plugin ->
          String.contains?(String.downcase(plugin.name), needle) or
            String.contains?(String.downcase(plugin.description), needle)
        end)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="cc-plugins">
      <header>
        <h2>Plugins</h2>
        <p class="cc-muted">
          Skills, commands and tools this chat can use. Hooks are never run.
        </p>
        <p :if={@error} class="cc-plugin-error" role="alert">{@error}</p>
      </header>
      <form
        id="cc-plugin-filter"
        phx-change="filter"
        phx-submit="filter"
        phx-target={@myself}
      >
        <input
          type="search"
          name="q"
          value={@q}
          class="cc-filter"
          placeholder="Filter plugins"
          aria-label="Filter plugins"
          autocomplete="off"
          phx-debounce="150"
        />
      </form>
      <% shown = visible(@plugins, @q) %>
      <p :if={shown == []} class="cc-muted">No plugins match.</p>
      <div class="cc-plugin-grid">
        <.card
          :for={plugin <- shown}
          plugin={plugin}
          tokens={Map.get(@tokens, plugin.id, %{})}
          default_on={Plugins.enabled?(plugin, @defaults, %{})}
          chat_on={@overrides && Plugins.enabled?(plugin, @defaults, @overrides)}
          overridden={@overrides != nil and Map.has_key?(@overrides, plugin.id)}
          target={@myself}
        />
      </div>
    </section>
    """
  end

  attr :plugin, :map, required: true
  attr :tokens, :map, required: true
  attr :default_on, :boolean, required: true
  attr :chat_on, :boolean, default: nil, doc: "nil when there is no chat"
  attr :overridden, :boolean, required: true
  attr :target, :any, required: true

  defp card(assigns) do
    ~H"""
    <article class="cc-plugin" data-plugin={@plugin.id}>
      <div class="cc-plugin-head">
        <h2 class="cc-plugin-name">{@plugin.name}</h2>
        <span :if={@plugin.version} class="cc-muted">{@plugin.version}</span>
        <span class="cc-badge">{source_label(@plugin.source)}</span>
        <button
          type="button"
          class="cc-switch"
          role="switch"
          aria-checked={to_string(@default_on)}
          aria-label={"Enable #{@plugin.name} by default"}
          title="Enabled by default"
          phx-click="toggle_default"
          phx-value-plugin={@plugin.id}
          phx-value-enabled={to_string(not @default_on)}
          phx-target={@target}
        ></button>
      </div>
      <p class="cc-plugin-desc">{@plugin.description}</p>
      <div :if={is_boolean(@chat_on)} class="cc-plugin-toggles">
        <span>This chat</span>
        <button
          type="button"
          class="cc-switch"
          role="switch"
          aria-checked={to_string(@chat_on)}
          aria-label={"Enable #{@plugin.name} in this chat"}
          phx-click="toggle_chat"
          phx-value-plugin={@plugin.id}
          phx-value-enabled={to_string(not @chat_on)}
          phx-target={@target}
        ></button>
        <button
          :if={@overridden}
          type="button"
          class="cc-btn"
          phx-click="reset_chat"
          phx-value-plugin={@plugin.id}
          phx-target={@target}
        >
          Use default
        </button>
      </div>
      <.section owner={@plugin.id} title="Skills" items={@plugin.skills}>
        <:row :let={skill}>
          <code>{label(@tokens, :skill, skill)}</code>
          <span>{skill.description}</span>
        </:row>
      </.section>
      <.section owner={@plugin.id} title="Commands" items={@plugin.commands}>
        <:row :let={command}>
          <code>{label(@tokens, :command, command)}</code>
          <span>{command.description}</span>
        </:row>
      </.section>
      <.section owner={@plugin.id} title="Agents" items={@plugin.agents}>
        <:row :let={agent}>
          <code>{agent.name}</code>
          <span>{agent.description}</span>
        </:row>
      </.section>
      <.section owner={@plugin.id} title="MCP servers" items={@plugin.mcp}>
        <:row :let={server}>
          <code>{server.name}</code>
          <span>{server.transport}</span>
          <span class="cc-badge">
            {if server.configured, do: "configured on host", else: "not configured"}
          </span>
        </:row>
      </.section>
      <p :if={@plugin.hooks > 0} class="cc-muted">{hooks_label(@plugin.hooks)}</p>
      <p :for={error <- Enum.take(@plugin.errors, row_cap())} class="cc-plugin-error">{error}</p>
    </article>
    """
  end

  attr :owner, :string, required: true
  attr :title, :string, required: true
  attr :items, :list, required: true
  slot :row, required: true

  defp section(assigns) do
    assigns = assign(assigns, :count, length(assigns.items))

    ~H"""
    <details
      :if={@count > 0}
      id={"cc-section-" <> Base.url_encode64(@owner <> "/" <> @title, padding: false)}
      class="cc-plugin-section"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary>{@title} ({@count})</summary>
      <ul>
        <li :for={item <- Enum.take(@items, row_cap())}>{render_slot(@row, item)}</li>
        <li :if={@count > row_cap()} class="cc-muted">and {@count - row_cap()} more</li>
      </ul>
    </details>
    """
  end

  defp row_cap, do: @row_cap

  # A skill shadowed by a command of the same name has no token of its own.
  defp label(tokens, kind, %{ref: ref, name: name}) do
    case tokens do
      %{{^kind, ^ref} => token} -> "/" <> token
      _ -> name
    end
  end

  defp source_label(:builtin), do: "Built-in"
  defp source_label(:directory), do: "Local"

  defp hooks_label(1), do: "1 hook declared — never run"
  defp hooks_label(count), do: "#{count} hooks declared — never run"
end
