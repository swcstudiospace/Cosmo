defmodule CosmoHostWeb.ChatComponents do
  @moduledoc """
  Function components of the chat at `/console/chat`: sidebar, top bar,
  transcript items, status cards and the composer. They render only what they
  are given and emit the events `CosmoHostWeb.ChatLive` handles. Icons are
  inline SVG (the host has no asset build).
  """
  use CosmoHostWeb, :html

  alias CosmoHost.Chat.Ansi
  alias CosmoHost.Chat.Commands
  alias CosmoHost.Chat.Diff
  alias CosmoHost.Chat.Highlight
  alias CosmoHost.Chat.Markdown
  alias CosmoHost.Chat.Transcript
  import CosmoHostWeb.StructuredComponents, only: [structured_output: 1]

  # Bytes of tool input or output shown, and of the one-line argument summary.
  @output_limit 20_000
  @summary_limit 80

  # Long user bubbles collapse into a details; short ones stay one span.
  @bubble_long_lines 12
  @bubble_long_bytes 1_200
  @bubble_preview_chars 120

  @efforts [{"Auto", "auto"}, {"low", "low"}, {"medium", "medium"}, {"high", "high"}]

  # --- sidebar -------------------------------------------------------------

  attr :rows, :list, required: true, doc: "chat rows, already filtered, newest first"
  attr :active_id, :string, default: nil
  attr :view, :atom, default: :chat, values: [:chat, :plugins, :automations, :tasks, :task]
  attr :query, :string, default: ""
  attr :renaming, :string, default: nil, doc: "id of the row being renamed"
  attr :show_archived, :boolean, default: false
  attr :now, DateTime, default: nil, doc: "clock for relative times; defaults to the current time"

  @spec sidebar(map()) :: Phoenix.LiveView.Rendered.t()
  def sidebar(assigns) do
    now = assigns.now || DateTime.utc_now()
    rows = assigns.rows || []

    assigns =
      assigns
      |> assign(:clock, now)
      |> assign(:query, assigns.query || "")
      |> assign(:groups, groups(rows, assigns.show_archived, now))
      |> assign(:any_archived, Enum.any?(rows, &(field(&1, :archived) == true)))

    ~H"""
    <aside id="cc-sidebar" class="cc-sidebar">
      <div class="cc-sidebar-top">
        <button type="button" class="cc-icon-btn" data-cc-toggle-sidebar aria-label="Toggle sidebar">
          <.cc_icon name={:sidebar} />
        </button>
        <form
          id="cc-search"
          class="cc-search"
          phx-change="search"
          phx-submit="search"
          role="search"
        >
          <input
            type="search"
            name="q"
            value={@query}
            placeholder="Search chats"
            aria-label="Search chats"
            autocomplete="off"
            phx-debounce="100"
          />
        </form>
      </div>

      <nav class="cc-nav">
        <.link
          patch={~p"/console/chat"}
          class={["cc-nav-item", @view == :chat && is_nil(@active_id) && "cc-nav-active"]}
          data-cc-new-chat
        >
          <.cc_icon name={:new_chat} /> New chat
        </.link>
        <.link
          patch="/console/chat/automations"
          class={["cc-nav-item", @view == :automations && "cc-nav-active"]}
        >
          <.cc_icon name={:automations} /> Automations
        </.link>
        <.link
          patch="/console/chat/tasks"
          class={["cc-nav-item", @view in [:tasks, :task] && "cc-nav-active"]}
        >
          <.cc_icon name={:tasks} /> Tasks
        </.link>
        <.link
          patch={customize_path(@active_id)}
          class={["cc-nav-item", @view == :plugins && "cc-nav-active"]}
        >
          <.cc_icon name={:plugins} /> Customize
        </.link>
        <a href="/console" class="cc-nav-item"><.cc_icon name={:console} /> Console</a>
      </nav>

      <div class="cc-chats">
        <section :for={{title, rows} <- @groups} class="cc-group">
          <h2 class="cc-group-title">{title}</h2>
          <ul class="cc-chat-list">
            <.chat_row
              :for={row <- rows}
              row={row}
              group={title}
              active={field(row, :id) == @active_id}
              renaming={field(row, :id) == @renaming}
              now={@clock}
            />
          </ul>
        </section>
        <button
          :if={@any_archived}
          type="button"
          class="cc-btn cc-show-archived"
          phx-click="toggle_archived"
        >
          {if @show_archived, do: "Hide archived", else: "Show archived"}
        </button>
      </div>
    </aside>
    """
  end

  attr :row, :map, required: true
  attr :group, :string, required: true
  attr :active, :boolean, required: true
  attr :renaming, :boolean, required: true
  attr :now, DateTime, required: true

  defp chat_row(assigns) do
    row = assigns.row
    id = to_string(field(row, :id) || "")
    sub = if assigns.group == "Projects", do: field(row, :project), else: field(row, :sub)
    at = field(row, :at)
    activity = field(row, :activity) || :idle
    pinned = field(row, :pinned) == true
    archived = field(row, :archived) == true

    assigns =
      assigns
      |> assign(:id_value, id)
      |> assign(:title, field(row, :title) || "")
      |> assign(:sub, sub)
      |> assign(:snippet, field(row, :snippet))
      |> assign(:activity, activity)
      |> assign(:pinned, pinned)
      |> assign(:archived, archived)
      |> assign(
        :relative,
        if(match?(%DateTime{}, at), do: relative_time(at, assigns.now), else: "")
      )

    ~H"""
    <li id={"chat-" <> @id_value} class={["cc-chat", @active && "cc-chat-active"]}>
      <form :if={@renaming} id={"rename-" <> @id_value} class="cc-rename" phx-submit="rename">
        <input type="hidden" name="chat_id" value={@id_value} />
        <input
          type="text"
          name="title"
          value={@title}
          maxlength="200"
          aria-label="Chat title"
          autocomplete="off"
          phx-mounted={JS.focus()}
        />
        <button type="submit" class="cc-btn">Save</button>
        <button type="button" class="cc-btn" phx-click="rename_cancel">Cancel</button>
      </form>
      <.link :if={!@renaming} patch={~p"/console/chat/#{@id_value}"} class="cc-chat-link">
        <span
          class={["cc-dot", "cc-dot-#{@activity}"]}
          role="img"
          aria-label={label(@activity)}
          title={label(@activity)}
        ></span>
        <span class="cc-chat-text">
          <span class="cc-chat-title">{@title}</span>
          <span :if={@sub not in [nil, ""]} class="cc-chat-sub">{@sub}</span>
          <span :if={@snippet not in [nil, ""]} class="cc-chat-snippet">{@snippet}</span>
        </span>
        <span class="cc-chat-time">{@relative}</span>
      </.link>
      <details
        :if={!@renaming}
        id={"chat-menu-" <> @id_value}
        class="cc-menu"
        phx-mounted={JS.ignore_attributes(["open"])}
      >
        <summary class="cc-icon-btn" aria-label="Chat actions"><.cc_icon name={:dots} /></summary>
        <div class="cc-menu-list" role="menu">
          <.menu_item event="rename_start" id={@id_value}>Rename</.menu_item>
          <.menu_item event={if @pinned, do: "unpin", else: "pin"} id={@id_value}>
            {if @pinned, do: "Unpin", else: "Pin"}
          </.menu_item>
          <.menu_item event={if @archived, do: "unarchive", else: "archive"} id={@id_value}>
            {if @archived, do: "Unarchive", else: "Archive"}
          </.menu_item>
          <button
            type="button"
            role="menuitem"
            class="cc-menu-item cc-danger"
            phx-click="delete"
            phx-value-id={@id_value}
            data-confirm="Delete this chat?"
          >
            Delete
          </button>
        </div>
      </details>
    </li>
    """
  end

  attr :event, :string, required: true
  attr :id, :string, required: true
  slot :inner_block, required: true

  defp menu_item(assigns) do
    ~H"""
    <button type="button" role="menuitem" class="cc-menu-item" phx-click={@event} phx-value-id={@id}>
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp customize_path(nil), do: ~p"/console/chat/plugins"
  defp customize_path(id), do: ~p"/console/chat/plugins?#{[chat: id]}"

  # Non-empty groups in display order; rows keep the order they came in.
  defp groups(rows, show_archived, now) do
    today = DateTime.to_date(now)

    {archived, live} = Enum.split_with(rows, &(field(&1, :archived) == true))
    pinned = Enum.filter(live, &(field(&1, :pinned) == true))
    rest = Enum.reject(live, &(field(&1, :pinned) == true))
    {projects, chats} = Enum.split_with(rest, &project_present?/1)

    time_groups =
      chats
      |> Enum.group_by(&time_group(&1, today))
      |> then(fn grouped ->
        for title <- ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"],
            rows = grouped[title],
            rows not in [nil, []],
            do: {title, rows}
      end)

    archived_group = if show_archived, do: [{"Archived", archived}], else: []

    [{"Pinned", pinned}, {"Projects", projects}]
    |> Enum.concat(time_groups)
    |> Enum.concat(archived_group)
    |> Enum.filter(fn {_title, group_rows} -> group_rows not in [nil, []] end)
  end

  defp project_present?(row) do
    present?(field(row, :project))
  end

  defp time_group(row, today) do
    case field(row, :at) do
      %DateTime{} = at -> time_group_title(Date.diff(today, DateTime.to_date(at)))
      _ -> "Older"
    end
  end

  defp time_group_title(days) when days <= 0, do: "Today"
  defp time_group_title(1), do: "Yesterday"
  defp time_group_title(days) when days <= 7, do: "Previous 7 days"
  defp time_group_title(days) when days <= 30, do: "Previous 30 days"
  defp time_group_title(_days), do: "Older"

  @doc "A compact age such as `now`, `5m`, `2h`, `3d`, `1mo` or `1y`; empty for `nil`."
  @spec relative_time(DateTime.t() | nil, DateTime.t()) :: String.t()
  def relative_time(nil, _now), do: ""

  def relative_time(%DateTime{} = at, %DateTime{} = now) do
    case DateTime.diff(now, at) do
      s when s < 60 -> "now"
      s when s < 3_600 -> "#{div(s, 60)}m"
      s when s < 86_400 -> "#{div(s, 3_600)}h"
      s when s < 30 * 86_400 -> "#{div(s, 86_400)}d"
      s when s < 365 * 86_400 -> "#{div(s, 30 * 86_400)}mo"
      s -> "#{div(s, 365 * 86_400)}y"
    end
  end

  def relative_time(_at, _now), do: ""

  # --- main column ---------------------------------------------------------

  attr :title, :string, required: true
  attr :activity, :atom, required: true
  attr :links, :list, default: [], doc: "links from the agent status"
  attr :usage, :map, default: nil, doc: "token usage, turn and session"
  attr :effort, :string, default: nil, doc: "effort level of the session"

  @spec topbar(map()) :: Phoenix.LiveView.Rendered.t()
  def topbar(assigns) do
    assigns =
      assigns
      |> assign(:links, assigns.links || [])
      |> assign(:usage_text, usage_chip(assigns.usage))

    ~H"""
    <header class="cc-topbar">
      <button
        type="button"
        class="cc-icon-btn cc-show-sidebar"
        data-cc-toggle-sidebar
        aria-label="Show sidebar"
      >
        <.cc_icon name={:sidebar} />
      </button>
      <h1 class="cc-title">{@title}</h1>
      <span :if={@activity != :new} class={["cc-state", "cc-state-#{@activity}"]}>
        {label(@activity)}
      </span>
      <div :if={@links != []} class="cc-links">
        <.topbar_link
          :for={link <- @links}
          url={field(link, :url)}
          label={link_label(link)}
        />
      </div>
      <span :if={@usage_text} class="cc-usage">{@usage_text}</span>
      <span :if={@effort not in [nil, ""]} class="cc-effort">effort: {visible(@effort)}</span>
      <button type="button" class="cc-icon-btn" data-cc-theme aria-label="Toggle theme">
        <.cc_icon name={:theme} />
      </button>
    </header>
    """
  end

  attr :url, :any, default: nil
  attr :label, :string, required: true

  defp topbar_link(assigns) do
    ~H"""
    <a
      :if={http_url?(@url)}
      class="cc-link"
      href={@url}
      target="_blank"
      rel="noopener noreferrer"
    >{@label}</a>
    <span :if={!http_url?(@url)} class="cc-link">{@label}</span>
    """
  end

  attr :item, :map, required: true, doc: "a `CosmoHost.Chat.Transcript` item"
  attr :id, :string, required: true, doc: "DOM id of the root element"
  attr :live, :map, default: nil, doc: "live stream text for a running call"

  @spec item(map()) :: Phoenix.LiveView.Rendered.t()
  def item(%{item: %{kind: :user}} = assigns) do
    item = assigns.item
    command = Map.get(item, :command)
    atts = attachment_paths(Map.get(item, :attachments, []))
    text = Map.get(item, :text) || ""
    line_count = length(String.split(text, "\n"))

    assigns =
      assigns
      |> assign(:command, command)
      |> assign(:atts, atts)
      |> assign(:text, text)
      |> assign(:long, long_bubble?(text, line_count))
      |> assign(:preview, bubble_preview(text))
      |> assign(:bubble_note, bubble_note(line_count, String.length(text)))

    ~H"""
    <article id={@id} class="cc-msg cc-msg-user">
      <div :if={!@command} class="cc-bubble">
        <div :if={@atts != []} class="cc-msg-atts">
          <span :for={path <- @atts} class="cc-att-chip">{visible(path)}</span>
        </div><details :if={@long} class="cc-bubble-long" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary>
            <span class="cc-bubble-preview">{@preview}</span><span class="cc-bubble-note">{@bubble_note}</span>
          </summary><pre class="cc-bubble-full" phx-no-format>{@text}</pre>
        </details><span :if={!@long} class="cc-bubble-text" phx-no-format>{@text}</span>
      </div>
      <div :if={@command} class="cc-bubble cc-bubble-command">
        <div :if={@atts != []} class="cc-msg-atts">
          <span :for={path <- @atts} class="cc-att-chip">{visible(path)}</span>
        </div>
        <details
          id={@id <> "-command"}
          class="cc-command"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary>
            <span class="cc-command-token">/{Map.get(@command, :token, "")}</span>
            <span class="cc-command-args">{Map.get(@command, :args, "")}</span>
          </summary>
          <pre class="cc-command-body" phx-no-format>{Map.get(@command, :instructions, "")}</pre>
        </details>
      </div>
    </article>
    """
  end

  def item(%{item: %{kind: :assistant}} = assigns) do
    ~H"""
    <article id={@id} class="cc-msg cc-msg-assistant">
      <div class="cc-md">{Markdown.to_html(Map.get(@item, :text, ""))}</div>
    </article>
    """
  end

  def item(%{item: %{kind: :tool}} = assigns) do
    item = assigns.item
    name = to_string(Map.get(item, :name) || "")
    args = Map.get(item, :args)
    status = Map.get(item, :status) || "ok"
    output = Map.get(item, :output)
    live = assigns[:live]

    assigns =
      assigns
      |> assign(:name, name)
      |> assign(:args, args)
      |> assign(:status, status)
      |> assign(:output, output)
      |> assign(:live, live)
      |> assign(:summary, tool_summary(name, args))
      |> assign(:badge, tool_badge(name))
      |> assign(:status_label, tool_status(status))

    ~H"""
    <details
      id={@id}
      class={["cc-tool", "cc-tool-#{@status}"]}
      data-cc-autoopen={to_string(@status == "running" or is_map(@live))}
      phx-hook="CcTool"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary>
        <span class="cc-tool-badge" aria-hidden="true">{@badge}</span>
        <span class="cc-tool-name">{visible(@name)}</span>
        <span class="cc-tool-args">{@summary}</span>
        <span class="cc-tool-status">
          <span :if={@status == "running"} class="cc-tool-spinner" aria-hidden="true"></span>{@status_label}
        </span>
      </summary>
      <.tool_body
        name={@name}
        args={@args}
        output={@output}
        live={@live}
        status={@status}
      />
    </details>
    """
  end

  def item(%{item: %{kind: :error}} = assigns) do
    assigns =
      assigns
      |> assign(:reason, Map.get(assigns.item, :reason))
      |> assign(:detail, Map.get(assigns.item, :detail))

    ~H"""
    <div id={@id} class="cc-error" role="alert">
      <p>
        {String.replace(to_string(@reason), "_", " ")}<span :if={@detail && @detail != @reason}>: {@detail}</span>
      </p>
      <button type="button" class="cc-btn" phx-click="retry">Retry</button>
    </div>
    """
  end

  # :note and :system
  def item(assigns) do
    ~H"""
    <div id={@id} class="cc-note">{Map.get(@item, :text, "")}</div>
    """
  end

  # --- tool bodies ---------------------------------------------------------

  defp tool_body(%{name: name} = assigns) when name in ["shell", "job_start"] do
    live = assigns[:live]
    has_live = is_map(live)
    {live_out, live_cut_out} = clip(stream_text(live, "stdout"), @output_limit)
    {live_err, live_cut_err} = clip(stream_text(live, "stderr"), @output_limit)
    {out, out_cut} = clip_output(assigns[:output])
    command = string_arg(assigns[:args], "command")

    assigns =
      assigns
      |> assign(:command, command)
      |> assign(:has_live, has_live)
      |> assign(:live_out, live_out)
      |> assign(:live_err, live_err)
      |> assign(:out, out)
      |> assign(:out_cut, out_cut or live_cut_out or live_cut_err)
      |> assign(:extra, extra_input?(assigns[:args]))
      |> assign(:input, clip_visible(pretty(assigns[:args])))

    ~H"""
    <div class="cc-tool-body">
      <div class="cc-terminal">
        <div class="cc-term-cmd">
          <span class="cc-term-prompt" aria-hidden="true">$</span>
          <code class="hl">{Highlight.code(@command, "bash")}</code>
        </div>
        <pre
          :if={@status == "running" and @has_live}
          class="cc-term-out"
          phx-no-format
        >{Ansi.to_html(@live_out)}<span class="cc-term-cursor" aria-hidden="true"></span></pre>
        <div
          :if={@status == "running" and @has_live and @live_err != ""}
          class="cc-term-stderr"
          phx-no-format
        >{Ansi.to_html(@live_err)}</div>
        <div :if={@status == "running" and !@has_live} class="cc-term-out">
          <span class="cc-tool-live">live</span><span
            class="cc-term-cursor"
            aria-hidden="true"
          ></span>
        </div>
        <pre
          :if={@out not in [nil, ""] and !(@status == "running" and @has_live)}
          class="cc-term-out"
          phx-no-format
        >{Ansi.to_html(@out)}</pre>
        <p :if={@out_cut} class="cc-muted cc-term-note">Output truncated at 20,000 bytes.</p>
      </div>
      <details :if={@extra} class="cc-tool-extra">
        <summary>Input</summary>
        <pre class="cc-tool-input" phx-no-format>{elem(@input, 0)}</pre>
        <p :if={elem(@input, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
      </details>
    </div>
    """
  end

  defp tool_body(%{name: "workspace_read"} = assigns) do
    path = path_arg(assigns[:args])
    {out, out_cut} = clip_output(assigns[:output])
    lang = if path != "", do: Highlight.language_for_path(path), else: nil

    assigns =
      assigns
      |> assign(:path, path)
      |> assign(:lang, lang)
      |> assign(:out, out)
      |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <.tool_path path={@path} />
      <pre :if={@out not in [nil, ""]} class="cc-file-out"><code class="hl">{Highlight.code(@out, @lang)}</code></pre>
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp tool_body(%{name: "workspace_edit"} = assigns) do
    path = path_arg(assigns[:args])
    raw_edits = arg(assigns[:args], "edits")
    edits = if raw_edits == nil, do: [], else: raw_edits
    diff = edit_diff(path, edits)
    fallback_source = if raw_edits == nil, do: assigns[:args], else: raw_edits
    {out, out_cut} = clip_output(assigns[:output])

    assigns =
      assigns
      |> assign(:path, path)
      |> assign(:diff, diff)
      |> assign(:fallback, clip_visible(pretty(fallback_source)))
      |> assign(:out, out)
      |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <.tool_path path={@path} />
      <div :if={@diff} class="cc-tool-diff cc-diff">{@diff}</div>
      <div :if={!@diff} class="cc-tool-fallback">
        <pre class="cc-tool-input" phx-no-format>{elem(@fallback, 0)}</pre>
        <p :if={elem(@fallback, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
      </div>
      <pre :if={@out not in [nil, ""]} class="cc-tool-output" phx-no-format>{@out}</pre>
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp tool_body(%{name: "workspace_write"} = assigns) do
    path = path_arg(assigns[:args])
    content = string_arg(assigns[:args], "content")
    diff = write_diff(path, content)
    {out, out_cut} = clip_output(assigns[:output])

    assigns =
      assigns
      |> assign(:path, path)
      |> assign(:diff, diff)
      |> assign(:fallback, clip_visible(pretty(assigns[:args])))
      |> assign(:out, out)
      |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <.tool_path path={@path} />
      <div :if={@diff} class="cc-tool-diff cc-diff">{@diff}</div>
      <div :if={!@diff} class="cc-tool-fallback">
        <pre class="cc-tool-input" phx-no-format>{elem(@fallback, 0)}</pre>
        <p :if={elem(@fallback, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
      </div>
      <pre :if={@out not in [nil, ""]} class="cc-tool-output" phx-no-format>{@out}</pre>
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp tool_body(%{name: "workspace_list"} = assigns) do
    path = path_arg(assigns[:args])
    {out, out_cut} = clip_output(assigns[:output])

    assigns =
      assigns
      |> assign(:path, path)
      |> assign(:out, out)
      |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <.tool_path path={@path} />
      <pre :if={@out not in [nil, ""]} class="cc-file-out cc-pre" phx-no-format>{@out}</pre>
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp tool_body(%{name: "workspace_search"} = assigns) do
    {out, out_cut} = clip_output(assigns[:output])
    assigns = assigns |> assign(:out, out) |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <pre :if={@out not in [nil, ""]} class="cc-pre" phx-no-format>{@out}</pre>
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp tool_body(assigns) do
    live = assigns[:live]
    has_live = is_map(live)
    {live_out, live_cut_out} = clip(stream_text(live, "stdout"), @output_limit)
    {live_err, live_cut_err} = clip(stream_text(live, "stderr"), @output_limit)
    {out, out_cut} = clip_output(assigns[:output])

    assigns =
      assigns
      |> assign(:input, clip_visible(pretty(assigns[:args])))
      |> assign(:has_live, has_live)
      |> assign(:live_out, live_out)
      |> assign(:live_err, live_err)
      |> assign(:live_cut, live_cut_out or live_cut_err)
      |> assign(:out, out)
      |> assign(:out_cut, out_cut)

    ~H"""
    <div class="cc-tool-body">
      <pre class="cc-tool-input" phx-no-format>{elem(@input, 0)}</pre>
      <p :if={elem(@input, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
      <div :if={@has_live} class="cc-terminal cc-tool-live">
        <pre class="cc-term-out" phx-no-format>{Ansi.to_html(@live_out)}<span
          :if={@status == "running"}
          class="cc-term-cursor"
          aria-hidden="true"
        ></span></pre>
        <div :if={@live_err != ""} class="cc-term-stderr" phx-no-format>{Ansi.to_html(@live_err)}</div>
        <p :if={@live_cut} class="cc-muted cc-term-note">Live output truncated at 20,000 bytes.</p>
      </div>
      <.structured_output :if={@out not in [nil, ""]} output={@out} />
      <p :if={@out_cut} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </div>
    """
  end

  attr :path, :string, default: ""

  defp tool_path(assigns) do
    ~H"""
    <button
      :if={@path not in [nil, ""]}
      type="button"
      class="cc-path"
      phx-click="open_file"
      phx-value-path={@path}
      data-path={@path}
    >{visible(@path)}</button>
    """
  end

  defp edit_diff(path, edits) do
    if valid_edits?(edits) do
      try do
        Diff.for_edit(path, nil, edits)
      rescue
        _ -> nil
      catch
        _, _ -> nil
      end
    end
  end

  defp valid_edits?(edits) when is_list(edits) do
    Enum.all?(edits, fn
      [start, stop, text] when is_integer(start) and is_integer(stop) and is_binary(text) ->
        true

      {start, stop, text} when is_integer(start) and is_integer(stop) and is_binary(text) ->
        true

      _other ->
        false
    end)
  end

  defp valid_edits?(_edits), do: false

  defp write_diff(path, content) do
    try do
      Diff.for_write(path, nil, content)
    rescue
      _ -> nil
    catch
      _, _ -> nil
    end
  end

  # --- pending -------------------------------------------------------------

  attr :pending, :list, required: true, doc: "submitted inputs not yet in the transcript"

  @spec pending(map()) :: Phoenix.LiveView.Rendered.t()
  def pending(assigns) do
    ~H"""
    <div :if={@pending not in [nil, []]} class="cc-pending">
      <div :for={entry <- @pending} class="cc-msg cc-msg-user cc-msg-pending">
        <div class="cc-bubble" phx-no-format>{pending_text(field(entry, :text))}</div>
        <div class="cc-pending-actions">
          <button
            type="button"
            class="cc-withdraw"
            phx-click="withdraw"
            phx-value-input_id={field(entry, :input_id)}
            aria-label="Remove queued message"
          >×</button>
          <span class="cc-muted">queued</span>
        </div>
      </div>
    </div>
    """
  end

  attr :plan, :list, default: nil, doc: ~s(steps as `%{"status", "step"}`)

  @spec plan(map()) :: Phoenix.LiveView.Rendered.t()
  def plan(assigns) do
    ~H"""
    <section :if={@plan not in [nil, []]} class="cc-card cc-plan">
      <h2>Plan</h2>
      <ol>
        <li
          :for={step <- @plan}
          class={["cc-plan-item", "cc-plan-#{step["status"]}"]}
          title={step["status"]}
        >
          {step["step"]}
        </li>
      </ol>
    </section>
    """
  end

  attr :approvals, :list, default: nil, doc: "pending approvals, oldest first"

  @doc "One card per pending approval. Only the first can be answered."
  @spec approvals(map()) :: Phoenix.LiveView.Rendered.t()
  def approvals(assigns) do
    ~H"""
    <section
      :for={{approval, index} <- Enum.with_index(@approvals || [])}
      class="cc-card cc-approval"
    >
      <h2>{if index == 0, do: "Approval needed", else: "Waiting for approval"}</h2>
      <code class="cc-approval-tool">{visible(approval["name"])}</code>
      <p :if={approval["reason"]} class="cc-muted">{visible(approval["reason"])}</p>
      <.approval_preview approval={approval} />
      <div :if={index == 0} class="cc-actions">
        <button
          type="button"
          class="cc-btn cc-btn-primary"
          phx-click="approval"
          phx-value-call_id={approval["id"]}
          phx-value-decision="approve"
        >
          Approve
        </button>
        <button
          type="button"
          class="cc-btn cc-danger"
          phx-click="approval"
          phx-value-call_id={approval["id"]}
          phx-value-decision="deny"
        >
          Deny
        </button>
      </div>
    </section>
    """
  end

  defp approval_preview(assigns) do
    approval = assigns.approval
    name = to_string(Map.get(approval, "name") || Map.get(approval, :name) || "")
    args = Map.get(approval, "args") || Map.get(approval, :args)
    path = path_arg(args)
    raw_edits = arg(args, "edits")
    edits = if raw_edits == nil, do: [], else: raw_edits
    content = string_arg(args, "content")
    kind = approval_kind(name)

    diff =
      case kind do
        :edit -> edit_diff(path, edits)
        :write -> write_diff(path, content)
        _ -> nil
      end

    fallback_edits = clip_visible(pretty(if(raw_edits == nil, do: args, else: raw_edits)))

    assigns =
      assigns
      |> assign(:kind, kind)
      |> assign(:args, args)
      |> assign(:path, path)
      |> assign(:command, visible(string_arg(args, "command")))
      |> assign(:pattern, visible(string_arg(args, "pattern")))
      |> assign(:glob, visible(string_arg(args, "glob")))
      |> assign(:offset_text, offset_limit_text(args))
      |> assign(:diff, diff)
      |> assign(:fallback_edits, fallback_edits)
      |> assign(:fallback_input, clip_visible(pretty(args)))

    ~H"""
    <div :if={@kind == :shell} class="cc-terminal">
      <div class="cc-term-cmd">
        <span class="cc-term-prompt" aria-hidden="true">$</span>
        <code class="hl">{Highlight.code(@command, "bash")}</code>
      </div>
    </div>
    <div :if={@kind == :read} class="cc-preview-line">
      <code class="cc-path">{visible(@path)}</code>
      <span :if={@offset_text != ""} class="cc-muted">{@offset_text}</span>
    </div>
    <div :if={@kind in [:edit, :write]} class="cc-preview-edit">
      <code class="cc-path">{visible(@path)}</code>
      <div :if={@diff} class="cc-tool-diff cc-diff">{@diff}</div>
      <.approval_fallback
        kind={@kind}
        diff={@diff}
        fallback_edits={@fallback_edits}
        fallback_input={@fallback_input}
      />
    </div>
    <p :if={@kind == :search} class="cc-preview-line">
      <code class="cc-path">{@pattern}</code><span :if={@path != ""}> in <code class="cc-path">{visible(
        @path
      )}</code></span><span :if={@glob != ""} class="cc-muted"> ({@glob})</span>
    </p>
    <pre :if={@kind == :default} phx-no-format>{visible(pretty(@args))}</pre>
    """
  end

  attr :kind, :atom, required: true
  attr :diff, :any, default: nil
  attr :fallback_edits, :any, required: true
  attr :fallback_input, :any, required: true

  defp approval_fallback(assigns) do
    ~H"""
    <div :if={!@diff and @kind == :edit} class="cc-tool-fallback">
      <pre class="cc-tool-input" phx-no-format>{elem(@fallback_edits, 0)}</pre>
      <p :if={elem(@fallback_edits, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
    </div>
    <div :if={!@diff and @kind == :write} class="cc-tool-fallback">
      <pre class="cc-tool-input" phx-no-format>{elem(@fallback_input, 0)}</pre>
      <p :if={elem(@fallback_input, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
    </div>
    """
  end

  defp approval_kind(name) when name in ["shell", "job_start"], do: :shell
  defp approval_kind("workspace_read"), do: :read
  defp approval_kind("workspace_edit"), do: :edit
  defp approval_kind("workspace_write"), do: :write
  defp approval_kind("workspace_search"), do: :search
  defp approval_kind(_name), do: :default

  defp offset_limit_text(args) do
    offset = arg(args, "offset")
    limit = arg(args, "limit")

    parts =
      [
        if(offset not in [nil, ""], do: "offset " <> visible(offset)),
        if(limit not in [nil, ""], do: "limit " <> visible(limit))
      ]
      |> Enum.reject(&is_nil/1)

    if parts == [], do: "", else: "(" <> Enum.join(parts, " · ") <> ")"
  end

  attr :questions, :list, default: nil, doc: "open questions of the agent"

  @spec questions(map()) :: Phoenix.LiveView.Rendered.t()
  def questions(assigns) do
    ~H"""
    <section :for={question <- @questions || []} class="cc-card cc-question">
      <p>{visible(question["question"])}</p>
      <div :if={question["choices"] not in [nil, []]} class="cc-choices">
        <button
          :for={choice <- question["choices"]}
          type="button"
          class="cc-pill"
          phx-click="answer"
          phx-value-question_id={question["id"]}
          phx-value-answer={choice}
        >
          {visible(choice)}
        </button>
      </div>
      <form id={"cc-answer-#{question["id"]}"} class="cc-answer" phx-submit="answer">
        <input type="hidden" name="question_id" value={question["id"]} />
        <input
          type="text"
          name="answer"
          placeholder="Type an answer"
          aria-label="Answer"
          autocomplete="off"
          required
        />
        <button type="submit" class="cc-btn">Answer</button>
      </form>
    </section>
    """
  end

  attr :activity, :atom, required: true
  attr :reason, :string, default: nil, doc: "why the session is held"
  attr :effort, :string, default: nil, doc: "effort level of the session"

  @spec thinking(map()) :: Phoenix.LiveView.Rendered.t()
  def thinking(assigns) do
    show_effort =
      assigns.effort not in [nil, ""] and assigns.activity in [:running, :planning, :held]

    assigns = assign(assigns, :show_effort, show_effort)

    ~H"""
    <div :if={@activity in [:running, :planning, :held]} class="cc-thinking" aria-live="polite">
      <span class="cc-spinner" aria-hidden="true"></span>
      <span class="cc-thinking-label">{(@activity == :held && @reason) || label(@activity)}</span>
      <span :if={@show_effort} class="cc-chip cc-thinking-effort">effort: {visible(@effort)}</span>
    </div>
    """
  end

  # --- composer ------------------------------------------------------------

  attr :draft, :string, default: ""
  attr :suggestions, :list, default: [], doc: "slash commands matching the draft"
  attr :running, :boolean, default: false
  attr :provider, :string, default: "muse"
  attr :providers, :list, default: [{"Muse", "muse"}, {"GrokBot", "grokbot"}]
  attr :effort, :string, default: "auto", values: ["auto", "low", "medium", "high"]
  attr :mode, :string, default: "execute", values: ["execute", "plan"]
  attr :workspaces, :list, default: [], doc: "workspaces for a new chat"
  attr :workspace, :string, default: nil, doc: "selected workspace for a new chat"
  attr :branch, :string, default: nil, doc: "branch of an open chat"
  attr :new_chat, :boolean, default: false
  attr :attachments, :list, default: []
  attr :attach_picker, :list, default: nil
  attr :plugins_path, :string, required: true
  attr :disabled_reason, :string, default: nil

  @spec composer(map()) :: Phoenix.LiveView.Rendered.t()
  def composer(assigns) do
    assigns =
      assigns
      |> assign(:efforts, @efforts)
      |> assign(:attachments_list, attachments(assigns.attachments))
      |> assign(:workspace_label, workspace_label(assigns.workspace, assigns.workspaces))
      |> assign(:picker_files, picker_files(assigns.attach_picker))

    ~H"""
    <div class="cc-composer-wrap">
      <div :if={@attach_picker != nil} class="cc-attach-picker">
        <p class="cc-attach-picker-title">Attach workspace files</p>
        <p :if={@picker_files == []} class="cc-muted">no files</p>
        <button
          :for={file <- @picker_files}
          type="button"
          class="cc-attach-option"
          phx-click="attach_add"
          phx-value-path={file}
        >
          {visible(file)}
        </button>
      </div>
      <div class="cc-chips">
        <span :if={!@new_chat && @workspace_label != ""} class="cc-chip cc-workspace">
          {@workspace_label}{if @branch, do: " · " <> visible(@branch)}
        </span>
        <button
          type="button"
          class="cc-chip"
          data-cc-mode-toggle
          phx-click="toggle_mode"
          aria-pressed={to_string(@mode == "plan")}
        >
          {if @mode == "plan", do: "Plan mode", else: "Execute"}
        </button>
      </div>
      <p :if={@disabled_reason} id="cc-disabled" class="cc-muted">{@disabled_reason}</p>
      <form
        id="cc-composer"
        class="cc-composer"
        phx-hook="CcComposer"
        phx-submit="send"
        phx-change="compose"
      >
        <input type="hidden" name="lane" value={if @running, do: "steering", else: "follow_up"} />
        <div
          :if={@suggestions != []}
          id="cc-slash"
          class="cc-slash"
          role="listbox"
          aria-label="Commands"
        >
          <button
            :for={{command, index} <- Enum.with_index(@suggestions)}
            type="button"
            id={"cc-slash-#{index}"}
            class="cc-slash-item"
            role="option"
            data-cc-command={"/#{command.token} "}
            aria-selected={to_string(index == 0)}
          >
            <span class="cc-slash-name">
              /{command.token}<span :if={command.hint}>{" " <> command.hint}</span>
            </span>
            <span class="cc-slash-desc">{command.description}</span>
            <span class="cc-slash-source">{command.plugin || "built-in"}</span>
          </button>
        </div>
        <div
          id="cc-mention"
          class="cc-slash cc-mention"
          role="listbox"
          aria-label="Files"
          hidden
        >
        </div>
        <div :if={@attachments_list != []} class="cc-attach-chips">
          <span :for={path <- @attachments_list} class="cc-attach-chip">
            {visible(path)}<button
              type="button"
              phx-click="attach_remove"
              phx-value-path={path}
              aria-label="Remove attachment"
            >×</button>
          </span>
        </div>
        <textarea
          id="cc-input"
          class="cc-input"
          name="content"
          rows="1"
          aria-label="Message"
          aria-controls={@suggestions != [] && "cc-slash"}
          aria-describedby={@disabled_reason && "cc-disabled"}
          maxlength="100000"
          placeholder="Plan, build, / for commands and skills"
          phx-debounce="100"
          disabled={@disabled_reason != nil}
        >{Phoenix.HTML.Form.normalize_value("textarea", @draft)}</textarea>
        <div class="cc-composer-bar">
          <button
            type="button"
            class="cc-icon-btn cc-attach"
            phx-click="attach_toggle"
            aria-label="Attach files"
            aria-expanded={to_string(@attach_picker != nil)}
          >
            <.cc_icon name={:paperclip} />
          </button>
          <.link patch={@plugins_path} class="cc-icon-btn" aria-label="Plugins" title="Plugins">
            <.cc_icon name={:plus} />
          </.link>
          <select class="cc-provider" name="provider" aria-label="Model">
            <option :for={{name, value} <- @providers} value={value} selected={value == @provider}>
              {name}
            </option>
          </select>
          <select class="cc-select cc-effort-select" name="effort" aria-label="Effort">
            <option :for={{name, value} <- @efforts} value={value} selected={value == @effort}>
              {name}
            </option>
          </select>
          <select
            :if={@new_chat}
            class="cc-select cc-workspace-select"
            name="workspace"
            aria-label="Workspace"
          >
            <option
              :for={workspace <- @workspaces}
              value={field(workspace, :path)}
              selected={field(workspace, :path) == @workspace}
            >
              {workspace_option_label(workspace)}
            </option>
          </select>
          <button
            type="submit"
            class={["cc-send", @running && "cc-steer"]}
            data-cc-send
            aria-label={if @running, do: "Steer", else: "Send"}
            disabled={@disabled_reason != nil}
          >
            <.cc_icon name={:send} />
          </button>
          <button
            :if={@running}
            type="button"
            class="cc-send cc-stop"
            phx-click="stop"
            aria-label="Stop"
          >
            <.cc_icon name={:stop} />
          </button>
        </div>
      </form>
    </div>
    """
  end

  attr :plugins_path, :string, required: true

  @spec empty_pills(map()) :: Phoenix.LiveView.Rendered.t()
  def empty_pills(assigns) do
    ~H"""
    <div class="cc-suggestions">
      <button
        type="button"
        class="cc-pill"
        phx-click="set_mode"
        phx-value-mode="plan"
        data-cc-focus-composer
      >
        Plan new idea <span class="cc-pill-hint">⇧Tab</span>
      </button>
      <button
        type="button"
        class="cc-pill"
        data-cc-command="Explain how this repository is laid out"
      >
        Explain this repository
      </button>
      <button type="button" class="cc-pill" data-cc-command="/help ">Show commands</button>
      <.link patch={@plugins_path} class="cc-pill">Add plugins</.link>
      <button type="button" class="cc-pill cc-pill-import" phx-click="import_claude">
        Import Claude Code chats
      </button>
      <button
        type="button"
        class="cc-pill cc-pill-import cc-pill-import-muse"
        phx-click="import_muse"
      >
        Import Muse chats
      </button>
    </div>
    """
  end

  attr :panel, :map, default: nil, doc: "open file: path, content and language"

  @spec file_panel(map()) :: Phoenix.LiveView.Rendered.t()
  def file_panel(assigns) do
    assigns =
      case assigns.panel do
        nil ->
          assigns

        panel when is_map(panel) ->
          assigns
          |> assign(:path, to_string(Map.get(panel, :path) || Map.get(panel, "path") || ""))
          |> assign(
            :content,
            to_string(Map.get(panel, :content) || Map.get(panel, "content") || "")
          )
          |> assign(:language, Map.get(panel, :language) || Map.get(panel, "language"))

        _other ->
          assign(assigns, panel: nil)
      end

    ~H"""
    <aside :if={@panel} id="cc-file-panel" class="cc-file-panel" aria-label="File viewer">
      <header class="cc-file-head">
        <code class="cc-file-path">{visible(@path)}</code>
        <button
          type="button"
          class="cc-icon-btn cc-file-close"
          phx-click="close_file"
          aria-label="Close file"
        >×</button>
      </header>
      <pre class="cc-file-code"><code class="hl">{Highlight.code(@content, @language)}</code></pre>
    </aside>
    """
  end

  # --- helpers -------------------------------------------------------------

  defp label(activity), do: Transcript.activity_label(activity)

  defp tool_status("running"), do: "…"
  defp tool_status("not_executed"), do: "not run"
  defp tool_status(status), do: status

  defp pending_text(text) do
    text = if is_binary(text), do: text, else: ""

    case Commands.parse_expanded(text) do
      {:ok, %{token: token, args: args}} -> String.trim_trailing("/#{token} #{args}")
      :error -> text
    end
  end

  defp tool_badge(name) when name in ["shell", "job_start", "bash", "Bash"], do: "$"
  defp tool_badge(name) when name in ["workspace_read", "ReadFile", "Read", "read_file"], do: "▤"
  defp tool_badge(name) when name in ["workspace_edit", "Edit", "edit_file"], do: "✎"
  defp tool_badge(name) when name in ["workspace_write", "Write", "write_file"], do: "✚"

  defp tool_badge(name)
       when name in ["workspace_list", "Glob", "ls", "list_dir", "read_skill"],
       do: "☰"

  defp tool_badge(name) when name in ["workspace_search", "Grep", "tool_search"], do: "⌕"
  defp tool_badge(_name), do: "⚙"

  defp tool_summary(name, args) when name in ["shell", "job_start", "bash", "Bash"] do
    case arg(args, "command") do
      command when is_binary(command) and command != "" -> summary_line("$ " <> command)
      _ -> args_summary(args)
    end
  end

  defp tool_summary("workspace_search", args) do
    pattern = string_arg(args, "pattern")
    path = path_arg(args)

    cond do
      pattern != "" and path != "" -> summary_line(pattern <> " in " <> path)
      pattern != "" -> summary_line(pattern)
      true -> args_summary(args)
    end
  end

  defp tool_summary(_name, args), do: args_summary(args)

  # The first meaningful string argument on one line.
  defp args_summary(args) when is_map(args) do
    preferred = ["command", "path", "pattern", "query", "relativePath", "file_path"]

    value =
      Enum.find_value(preferred, fn key ->
        case arg(args, key) do
          text when is_binary(text) and text != "" -> text
          _ -> nil
        end
      end) ||
        args
        |> Enum.sort()
        |> Enum.find_value(fn
          {_key, text} when is_binary(text) and text != "" -> text
          _ -> nil
        end)

    summary_line(value || "")
  end

  defp args_summary(_args), do: ""

  defp summary_line(value) do
    # Cut before collapsing whitespace: an argument can be a whole file.
    {head, _cut?} = clip(to_string(value), @summary_limit * 4)
    line = head |> String.split() |> Enum.join(" ") |> visible()

    case clip(line, @summary_limit) do
      {line, false} -> line
      _ -> elem(clip(line, @summary_limit - byte_size("…")), 0) <> "…"
    end
  end

  defp extra_input?(args) when is_map(args) do
    Enum.any?(args, fn {key, _value} -> to_string(key) != "command" end)
  end

  defp extra_input?(args), do: args not in [nil, ""]

  defp path_arg(args) do
    case arg(args, "path") do
      path when is_binary(path) -> path
      _ -> ""
    end
  end

  defp string_arg(args, key) do
    case arg(args, key) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp arg(args, key) when is_map(args) and is_binary(key) do
    case Map.fetch(args, key) do
      {:ok, value} -> value
      :error -> Map.get(args, String.to_atom(key))
    end
  end

  defp arg(_args, _key), do: nil

  # Read a field from a map with either atom or string keys.
  defp field(map, key) when is_map(map) and is_atom(key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp field(_map, _key), do: nil

  defp string_field(map, key) do
    case field(map, key) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(nil), do: false
  defp present?(_value), do: true

  defp http_url?(url) when is_binary(url) do
    String.starts_with?(url, "http://") or String.starts_with?(url, "https://")
  end

  defp http_url?(_url), do: false

  defp link_label(link) do
    base =
      Enum.find_value(
        [field(link, :repo), field(link, :project), field(link, :key), field(link, :system)],
        fn value -> if present?(value), do: value end
      )

    issue = field(link, :issue)
    pr = field(link, :pr)

    [base, field(link, :branch), issue && "#" <> to_string(issue), pr && "!" <> to_string(pr)]
    |> Enum.filter(&present?/1)
    |> Enum.map_join(" · ", &to_string/1)
    |> visible()
  end

  defp usage_chip(nil), do: nil

  defp usage_chip(usage) when is_map(usage) do
    turn = field(usage, :turn)
    session = field(usage, :session)
    pick = if non_zero_usage?(turn), do: turn, else: session

    case pick do
      map when is_map(map) ->
        input = number_field(map, :input)
        output = number_field(map, :output)

        if input == 0 and output == 0 do
          nil
        else
          "#{compact_count(input)}↑ #{compact_count(output)}↓ tokens"
        end

      _ ->
        nil
    end
  end

  defp usage_chip(_usage), do: nil

  defp non_zero_usage?(map) when is_map(map) do
    number_field(map, :input) > 0 or number_field(map, :output) > 0
  end

  defp non_zero_usage?(_map), do: false

  defp number_field(map, key) do
    case field(map, key) do
      number when is_integer(number) -> number
      number when is_float(number) -> round(number)
      text when is_binary(text) -> parse_int(text)
      _ -> 0
    end
  end

  defp parse_int(text) do
    case Integer.parse(text) do
      {number, _rest} -> number
      :error -> 0
    end
  end

  defp compact_count(number) when is_integer(number) and number >= 1_000 do
    value = Float.round(number / 1_000, 1)

    text =
      if value == trunc(value),
        do: Integer.to_string(trunc(value)),
        else: :erlang.float_to_binary(value, decimals: 1)

    text <> "k"
  end

  defp compact_count(number) when is_integer(number), do: Integer.to_string(number)
  defp compact_count(number) when is_float(number), do: compact_count(round(number))
  defp compact_count(number), do: to_string(number)

  defp long_bubble?(text, line_count) do
    byte_size(text) > @bubble_long_bytes or line_count > @bubble_long_lines
  end

  defp bubble_preview(text) do
    first = text |> String.split("\n", parts: 2) |> hd() |> String.trim()

    cond do
      first == "" ->
        "Full message"

      String.length(first) > @bubble_preview_chars ->
        String.slice(first, 0, @bubble_preview_chars) <> "…"

      true ->
        first
    end
  end

  defp bubble_note(line_count, char_count) do
    " · " <> delimit(line_count) <> " lines · " <> delimit(char_count) <> " chars"
  end

  defp delimit(number) when is_integer(number) do
    number
    |> Integer.to_string()
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.map_join(",", &Enum.join/1)
    |> String.reverse()
  end

  defp attachment_paths(list) when is_list(list) do
    list
    |> Enum.map(&file_path/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp attachment_paths(_list), do: []

  defp file_path(entry) when is_map(entry) do
    case Map.get(entry, :path) || Map.get(entry, "path") do
      path when is_binary(path) -> path
      _ -> ""
    end
  end

  defp file_path(path) when is_binary(path), do: path
  defp file_path(_entry), do: ""

  defp attachments(list) when is_list(list), do: attachment_paths(list)
  defp attachments(_list), do: []

  defp picker_files(list) when is_list(list) do
    list
    |> attachment_paths()
    |> Enum.take(40)
  end

  defp picker_files(_list), do: []

  defp workspace_option_label(workspace) do
    label = string_field(workspace, :label)
    label = if label == "", do: string_field(workspace, :path), else: label
    branch = string_field(workspace, :branch)

    text = if branch == "", do: visible(label), else: visible(label) <> " · " <> visible(branch)
    text
  end

  defp workspace_label(path, workspaces) when is_binary(path) and path != "" do
    matched =
      case workspaces do
        list when is_list(list) ->
          Enum.find_value(list, fn workspace ->
            if string_field(workspace, :path) == path do
              label = string_field(workspace, :label)
              if label != "", do: visible(label), else: nil
            end
          end)

        _ ->
          nil
      end

    matched || visible(Path.basename(path))
  end

  defp workspace_label(_path, _workspaces), do: ""

  defp pretty(args), do: Jason.encode!(args, pretty: true)

  defp clip_output(nil), do: {nil, false}

  defp clip_output(text) when is_binary(text) do
    {clipped, cut?} = clip(text, @output_limit)
    {clipped, cut?}
  end

  defp clip_output(other), do: clip(to_string(other), @output_limit)

  defp stream_text(live, key) when is_map(live) do
    case arg(live, key) do
      text when is_binary(text) -> text
      _ -> ""
    end
  end

  defp stream_text(_live, _key), do: ""

  # Display only: control and format characters (bidi overrides, zero-width)
  # would hide or reorder what the operator reads, so they are spelled out.
  defp visible(value) do
    String.replace(to_string(value), ~r/(?![\n\t])[\p{Cc}\p{Cf}]/u, fn <<point::utf8>> ->
      "\\u{" <> String.pad_leading(Integer.to_string(point, 16), 4, "0") <> "}"
    end)
  end

  # Cut before escaping so that a huge input is not scanned, and after it
  # because escapes are longer than what they replace.
  defp clip_visible(text) do
    {head, cut?} = clip(text, @output_limit)
    {shown, cut_again?} = clip(visible(head), @output_limit)
    {shown, cut? or cut_again?}
  end

  # `{shown, truncated?}`, at most `limit` bytes ending on a codepoint boundary.
  # Bytes, not graphemes: one grapheme can be megabytes of combining marks.
  defp clip(text, limit) when byte_size(text) <= limit, do: {text, false}
  defp clip(text, limit), do: {binary_part(text, 0, boundary(text, limit)), true}

  defp boundary(text, at) do
    if at > 0 and :binary.at(text, at) in 0x80..0xBF,
      do: boundary(text, at - 1),
      else: at
  end

  # --- tasks ---------------------------------------------------------------

  attr :tasks, :list, required: true
  attr :tasks_error, :string, default: nil
  attr :seats, :list, required: true
  attr :task_error, :string, default: nil
  attr :task_pending, :boolean, default: false
  attr :now, DateTime, default: nil

  @spec tasks_index(map()) :: Phoenix.LiveView.Rendered.t()
  def tasks_index(assigns) do
    assigns = assign(assigns, :clock, assigns.now || DateTime.utc_now())

    ~H"""
    <div id="cc-tasks" class="cc-tasks">
      <div class="cc-tasks-head">
        <h1>Tasks</h1>
        <p class="cc-tasks-sub">
          Work orders on the Muse Session Provider — started here or in the Muse AI application.
        </p>
      </div>
      <div :if={@tasks_error} class="cc-task-error" role="alert">{@tasks_error}</div>
      <form id="cc-task-form" class="cc-task-form" phx-submit="originate_task">
        <textarea
          name="task"
          rows="2"
          placeholder="What should Muse do? The task lands in Muse as a work order."
          aria-label="Task prompt"
        ></textarea>
        <div class="cc-task-form-row">
          <select name="seat" aria-label="Seat">
            <option :for={s <- @seats} value={s}>{s}</option>
          </select>
          <button type="submit" class="cc-btn cc-btn-primary" disabled={@task_pending}>
            {if @task_pending, do: "Sending to Muse…", else: "Start task"}
          </button>
        </div>
        <p :if={@task_error} class="cc-task-error">{@task_error}</p>
      </form>
      <ul :if={@tasks != []} class="cc-task-list">
        <li :for={t <- @tasks} class="cc-task-item" id={"task-" <> to_string(t["id"])}>
          <.link patch={~p"/console/chat/tasks/#{t["id"]}"} class="cc-task-link">
            <span
              class={["cc-task-dot", "cc-task-dot-" <> task_status_class(t["status"])]}
              aria-hidden="true"
            ></span>
            <span class="cc-task-main">
              <span class="cc-task-title">{task_title(t)}</span>
              <span class="cc-task-meta">{task_meta(t, @clock)}</span>
            </span>
            <span class="cc-task-id">{t["id"]}</span>
          </.link>
        </li>
      </ul>
      <p :if={@tasks == [] and is_nil(@tasks_error)} class="cc-task-empty">
        No tasks yet. Start one above — it lands in Muse as a work order.
      </p>
    </div>
    """
  end

  attr :task, :map, required: true
  attr :prompt, :string, default: nil
  attr :events, :list, default: []
  attr :transitions, :list, default: []
  attr :hitl, :list, default: []
  attr :steering, :list, default: []
  attr :now, DateTime, default: nil

  @spec task_detail(map()) :: Phoenix.LiveView.Rendered.t()
  def task_detail(assigns) do
    ~H"""
    <div id="cc-task" class="cc-task">
      <.link patch="/console/chat/tasks" class="cc-back">← Tasks</.link>
      <div class="cc-task-head">
        <h1 class="cc-task-heading">{task_title(@task)}</h1>
        <div class="cc-task-badges">
          <span class={["cc-task-status", "cc-task-status-" <> task_status_class(@task["status"])]}>
            {@task["status"]}
          </span>
          <span :if={present?(@task["seat"])} class="cc-task-badge">{@task["seat"]}</span>
          <span :if={present?(@task["claimed_by"])} class="cc-task-badge">
            claimed by {@task["claimed_by"]}
          </span>
          <span class="cc-task-badge">{@task["id"]}</span>
        </div>
        <p class="cc-task-meta">
          caller {@task["caller"]} · created {@task["created_at"]} · updated {@task["updated_at"]}<span :if={
            present?(@task["completed_at"])
          }> · completed {@task["completed_at"]}</span>
        </p>
      </div>

      <section :if={@transitions != []} class="cc-task-section">
        <h2>Transitions</h2>
        <ol class="cc-transitions">
          <li :for={t <- @transitions} class="cc-transition">
            <span class="cc-transition-seq">{t["seq"]}</span>
            <span class="cc-transition-flow">
              {if present?(t["from"]), do: t["from"], else: "—"} → {t["to"]}
            </span>
            <span class="cc-transition-event">{t["event"]}</span>
            <time class="cc-transition-at">{t["at"]}</time>
          </li>
        </ol>
      </section>

      <section :if={present?(@prompt)} class="cc-task-section">
        <h2>Prompt</h2>
        <pre class="cc-task-prompt">{@prompt}</pre>
      </section>

      <section :if={@hitl != []} class="cc-task-section">
        <h2>Questions</h2>
        <div class="cc-hitl">
          <div :for={q <- @hitl} class="cc-hitl-row">
            <p class="cc-hitl-q">{q["question"]}</p>
            <p class="cc-hitl-meta">
              {q["status"]}<span :if={present?(q["answer"])}> · {q["answer"]}</span>
            </p>
          </div>
        </div>
      </section>

      <section :if={@events != []} class="cc-task-section">
        <h2>Events</h2>
        <ol class="cc-events">
          <li :for={e <- @events} class="cc-event">
            <span class="cc-event-seq">{e["seq"]}</span>
            <span class="cc-event-class">{e["class"]}</span>
            <span class="cc-event-author">{e["author"]}</span>
            <span class="cc-event-summary">{e["summary"]}</span>
            <time class="cc-event-at">{e["at"]}</time>
          </li>
        </ol>
      </section>

      <section :if={present?(@task["summary"])} class="cc-task-section">
        <h2>Summary</h2>
        <pre class="cc-task-summary">{@task["summary"]}</pre>
      </section>

      <section :if={@steering != []} class="cc-task-section">
        <h2>Steering</h2>
        <ul class="cc-steering">
          <li :for={s <- @steering} class="cc-steering-row">
            <span class="cc-steering-actor">{s["actor"]}</span>
            <span class="cc-steering-action">{s["action"]}</span>
            <span class="cc-steering-outcome">{s["outcome"]}</span>
            <time class="cc-steering-at">{s["at"]}</time>
          </li>
        </ul>
      </section>
    </div>
    """
  end

  attr :transitions, :list, required: true

  @spec continuum_panel(map()) :: Phoenix.LiveView.Rendered.t()
  def continuum_panel(assigns) do
    ~H"""
    <details class="cc-continuum">
      <summary class="cc-continuum-summary">
        Continuum <span class="cc-continuum-count">{length(@transitions)} transitions</span>
      </summary>
      <ol class="cc-continuum-list">
        <li :for={t <- @transitions} class="cc-continuum-row">
          <span class="cc-continuum-node">{t["node_id"]}</span>
          <span class="cc-continuum-flow">{t["from"]} → {t["to"]}</span>
          <span class="cc-continuum-event">{t["event"]}</span>
          <time class="cc-continuum-at">{t["at"]}</time>
          <span :if={t["note"] not in [nil, ""]} class="cc-continuum-note">{t["note"]}</span>
        </li>
      </ol>
    </details>
    """
  end

  defp task_status_class(status) when is_binary(status) do
    case String.downcase(status) do
      "queued" -> "queued"
      "claimed" -> "running"
      "running" -> "running"
      "waiting_hitl" -> "hitl"
      "completed" -> "done"
      "failed" -> "failed"
      "cancelled" -> "cancelled"
      _other -> "unknown"
    end
  end

  defp task_status_class(_status), do: "unknown"

  defp task_title(%{"title" => title} = task) do
    if present?(title), do: title, else: to_string(task["id"])
  end

  defp task_title(%{"id" => id}), do: to_string(id)
  defp task_title(_task), do: ""

  defp task_meta(task, now) do
    at = task_time(task) |> relative_time(now)

    [task["status"], task["seat"], task["claimed_by"], at]
    |> Enum.filter(&present?/1)
    |> Enum.join(" · ")
  end

  defp task_time(task) do
    raw =
      case task["updated_at"] do
        value when is_binary(value) and value != "" -> value
        _other -> task["created_at"]
      end

    with true <- is_binary(raw),
         {:ok, at, _offset} <- DateTime.from_iso8601(raw) do
      at
    else
      _other -> nil
    end
  end

  # --- icons ---------------------------------------------------------------

  attr :name, :atom, required: true

  defp cc_icon(assigns) do
    ~H"""
    <svg
      class="cc-icon"
      viewBox="0 0 24 24"
      width="16"
      height="16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <path d={icon_path(@name)} />
    </svg>
    """
  end

  defp icon_path(:sidebar), do: "M4 4h16v16H4zM9 4v16"
  defp icon_path(:new_chat), do: "M12 4H4v16h16v-8M18 3l3 3-9 9H9v-3z"
  defp icon_path(:automations), do: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 7v5l3 2"
  defp icon_path(:tasks), do: "M9 6h11M9 12h11M9 18h11M4 6h.01M4 12h.01M4 18h.01"
  defp icon_path(:plugins), do: "M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM17 14v6M14 17h6"
  defp icon_path(:console), do: "M4 5h16v14H4zM7 9l3 3-3 3M13 15h4"
  defp icon_path(:paperclip), do: "M9 12l5-5a3 3 0 0 1 4 4l-7 7a5 5 0 0 1-7-7l7-7"

  defp icon_path(:theme),
    do: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 3v18M12 8h6M12 12h9M12 16h6"

  defp icon_path(:dots), do: "M5 12h.01M12 12h.01M19 12h.01"
  defp icon_path(:plus), do: "M12 5v14M5 12h14"
  defp icon_path(:send), do: "M12 19V5M6 11l6-6 6 6"
  defp icon_path(:stop), do: "M7 7h10v10H7z"
end
