defmodule CosmoHostWeb.ChatComponents do
  @moduledoc """
  Function components of the chat at `/console/chat`: sidebar, top bar,
  transcript items, status cards and the composer. They render only what they
  are given and emit the events `CosmoHostWeb.ChatLive` handles. Icons are
  inline SVG (the host has no asset build).
  """
  use CosmoHostWeb, :html

  alias CosmoHost.Chat.Commands
  alias CosmoHost.Chat.Markdown
  alias CosmoHost.Chat.Transcript

  # Bytes of tool input or output shown, and of the one-line argument summary.
  @output_limit 20_000
  @summary_limit 120

  # --- sidebar -------------------------------------------------------------

  attr :rows, :list, required: true, doc: "chat rows, newest first"
  attr :active_id, :string, default: nil
  attr :view, :atom, default: :chat, values: [:chat, :plugins]
  attr :query, :string, default: ""
  attr :renaming, :string, default: nil, doc: "id of the row being renamed"
  attr :show_archived, :boolean, default: false
  attr :now, DateTime, default: nil, doc: "clock for relative times; defaults to the current time"

  @spec sidebar(map()) :: Phoenix.LiveView.Rendered.t()
  def sidebar(assigns) do
    now = assigns.now || DateTime.utc_now()

    assigns =
      assigns
      |> assign(:clock, now)
      |> assign(:groups, groups(assigns.rows, assigns.query, assigns.show_archived, now))
      |> assign(:any_archived, Enum.any?(assigns.rows, & &1.archived))

    ~H"""
    <aside id="cc-sidebar" class="cc-sidebar">
      <div class="cc-sidebar-top">
        <button type="button" class="cc-icon-btn" data-cc-toggle-sidebar aria-label="Toggle sidebar">
          <.cc_icon name={:sidebar} />
        </button>
        <form id="cc-search" class="cc-search" phx-change="search" phx-submit="search" role="search">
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
        >
          <.cc_icon name={:new_chat} /> New chat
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
              active={row.id == @active_id}
              renaming={row.id == @renaming}
              now={@clock}
            />
          </ul>
        </section>
        <button :if={@any_archived} type="button" class="cc-btn" phx-click="toggle_archived">
          {if @show_archived, do: "Hide archived", else: "Show archived"}
        </button>
      </div>
    </aside>
    """
  end

  attr :row, :map, required: true
  attr :active, :boolean, required: true
  attr :renaming, :boolean, required: true
  attr :now, DateTime, required: true

  defp chat_row(assigns) do
    ~H"""
    <li id={"chat-" <> @row.id} class={["cc-chat", @active && "cc-chat-active"]}>
      <form :if={@renaming} id={"rename-" <> @row.id} class="cc-rename" phx-submit="rename">
        <input type="hidden" name="chat_id" value={@row.id} />
        <input
          type="text"
          name="title"
          value={@row.title}
          maxlength="200"
          aria-label="Chat title"
          autocomplete="off"
          phx-mounted={JS.focus()}
        />
        <button type="submit" class="cc-btn">Save</button>
        <button type="button" class="cc-btn" phx-click="rename_cancel">Cancel</button>
      </form>
      <.link :if={!@renaming} patch={~p"/console/chat/#{@row.id}"} class="cc-chat-link">
        <span
          class={["cc-dot", "cc-dot-#{@row.activity}"]}
          role="img"
          aria-label={label(@row.activity)}
          title={label(@row.activity)}
        ></span>
        <span class="cc-chat-text">
          <span class="cc-chat-title">{@row.title}</span>
          <span :if={@row.sub} class="cc-chat-sub">{@row.sub}</span>
        </span>
        <span class="cc-chat-time">{relative_time(@row.at, @now)}</span>
      </.link>
      <details
        :if={!@renaming}
        id={"chat-menu-" <> @row.id}
        class="cc-menu"
        phx-mounted={JS.ignore_attributes(["open"])}
      >
        <summary class="cc-icon-btn" aria-label="Chat actions"><.cc_icon name={:dots} /></summary>
        <div class="cc-menu-list" role="menu">
          <.menu_item event="rename_start" id={@row.id}>Rename</.menu_item>
          <.menu_item event={if @row.pinned, do: "unpin", else: "pin"} id={@row.id}>
            {if @row.pinned, do: "Unpin", else: "Pin"}
          </.menu_item>
          <.menu_item event={if @row.archived, do: "unarchive", else: "archive"} id={@row.id}>
            {if @row.archived, do: "Unarchive", else: "Archive"}
          </.menu_item>
          <button
            type="button"
            role="menuitem"
            class="cc-menu-item cc-danger"
            phx-click="delete"
            phx-value-id={@row.id}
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
  defp groups(rows, query, show_archived, now) do
    needle = query |> to_string() |> String.trim() |> String.downcase()
    today = DateTime.to_date(now)

    grouped =
      rows
      |> Enum.filter(&(needle == "" or String.contains?(String.downcase(&1.title), needle)))
      |> Enum.group_by(&group_of(&1, today))

    titles = ["Pinned", "Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"]
    titles = if show_archived, do: titles ++ ["Archived"], else: titles

    for title <- titles, group = grouped[title], do: {title, group}
  end

  defp group_of(%{archived: true}, _today), do: "Archived"
  defp group_of(%{pinned: true}, _today), do: "Pinned"
  defp group_of(%{at: nil}, _today), do: "Older"

  defp group_of(%{at: at}, today) do
    case Date.diff(today, DateTime.to_date(at)) do
      days when days <= 0 -> "Today"
      1 -> "Yesterday"
      days when days <= 7 -> "Previous 7 days"
      days when days <= 30 -> "Previous 30 days"
      _ -> "Older"
    end
  end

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

  # --- main column ---------------------------------------------------------

  attr :title, :string, required: true
  attr :activity, :atom, required: true

  @spec topbar(map()) :: Phoenix.LiveView.Rendered.t()
  def topbar(assigns) do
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
      <button type="button" class="cc-icon-btn" data-cc-theme aria-label="Toggle theme">
        <.cc_icon name={:theme} />
      </button>
    </header>
    """
  end

  attr :item, :map, required: true, doc: "a `CosmoHost.Chat.Transcript` item"
  attr :id, :string, required: true, doc: "DOM id of the root element"

  @spec item(map()) :: Phoenix.LiveView.Rendered.t()
  def item(%{item: %{kind: :user}} = assigns) do
    ~H"""
    <article id={@id} class="cc-msg cc-msg-user">
      <div :if={!@item.command} class="cc-bubble" phx-no-format>{@item.text}</div>
      <div :if={@item.command} class="cc-bubble cc-bubble-command">
        <details
          id={@id <> "-command"}
          class="cc-command"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary>
            <span class="cc-command-token">/{@item.command.token}</span>
            <span class="cc-command-args">{@item.command.args}</span>
          </summary>
          <pre class="cc-command-body" phx-no-format>{@item.command.instructions}</pre>
        </details>
      </div>
    </article>
    """
  end

  def item(%{item: %{kind: :assistant}} = assigns) do
    ~H"""
    <article id={@id} class="cc-msg cc-msg-assistant">
      <div class="cc-md">{Markdown.to_html(@item.text)}</div>
    </article>
    """
  end

  def item(%{item: %{kind: :tool}} = assigns) do
    assigns =
      assigns
      |> assign(:summary, args_summary(assigns.item.args))
      |> assign(:input, clip_visible(pretty(assigns.item.args)))
      |> assign(:output, assigns.item.output && clip(assigns.item.output, @output_limit))

    ~H"""
    <details
      id={@id}
      class={["cc-tool", "cc-tool-#{@item.status}"]}
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary>
        <span class="cc-tool-name">{visible(@item.name)}</span>
        <span class="cc-tool-args">{@summary}</span>
        <span class="cc-tool-status">{tool_status(@item.status)}</span>
      </summary>
      <pre class="cc-tool-input" phx-no-format>{elem(@input, 0)}</pre>
      <p :if={elem(@input, 1)} class="cc-muted">Input truncated at 20,000 bytes.</p>
      <pre :if={@output} class="cc-tool-output" phx-no-format>{elem(@output, 0)}</pre>
      <p :if={@output && elem(@output, 1)} class="cc-muted">Output truncated at 20,000 bytes.</p>
    </details>
    """
  end

  def item(%{item: %{kind: :error}} = assigns) do
    ~H"""
    <div id={@id} class="cc-error" role="alert">
      <p>
        {String.replace(to_string(@item.reason), "_", " ")}<span :if={
          @item.detail && @item.detail != @item.reason
        }>: {@item.detail}</span>
      </p>
      <button type="button" class="cc-btn" phx-click="retry">Retry</button>
    </div>
    """
  end

  # :note and :system
  def item(assigns) do
    ~H"""
    <div id={@id} class="cc-note">{@item.text}</div>
    """
  end

  attr :pending, :list, required: true, doc: "submitted inputs not yet in the transcript"

  @spec pending(map()) :: Phoenix.LiveView.Rendered.t()
  def pending(assigns) do
    ~H"""
    <div :if={@pending != []} class="cc-pending">
      <div :for={entry <- @pending} class="cc-msg cc-msg-user cc-msg-pending">
        <div class="cc-bubble" phx-no-format>{pending_text(entry.text)}</div>
        <span class="cc-muted">queued</span>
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
      <code>{visible(approval["name"])}</code>
      <p :if={approval["reason"]} class="cc-muted">{visible(approval["reason"])}</p>
      <pre phx-no-format>{visible(pretty(approval["args"]))}</pre>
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

  @spec thinking(map()) :: Phoenix.LiveView.Rendered.t()
  def thinking(assigns) do
    ~H"""
    <div :if={@activity in [:running, :planning, :held]} class="cc-thinking" aria-live="polite">
      <span class="cc-spinner" aria-hidden="true"></span>
      <span>{(@activity == :held && @reason) || label(@activity)}</span>
    </div>
    """
  end

  # --- composer ------------------------------------------------------------

  attr :draft, :string, default: ""
  attr :suggestions, :list, default: [], doc: "slash commands matching the draft"
  attr :running, :boolean, default: false
  attr :provider, :string, default: "muse"
  attr :providers, :list, default: [{"Muse", "muse"}, {"GrokBot", "grokbot"}]
  attr :mode, :string, default: "execute", values: ["execute", "plan"]
  attr :workspace, :string, default: nil
  attr :plugins_path, :string, required: true
  attr :disabled_reason, :string, default: nil

  @spec composer(map()) :: Phoenix.LiveView.Rendered.t()
  def composer(assigns) do
    ~H"""
    <div class="cc-composer-wrap">
      <div class="cc-chips">
        <span :if={@workspace} class="cc-chip">{@workspace}</span>
        <button
          type="button"
          class="cc-chip"
          data-cc-mode-toggle
          phx-click="toggle_mode"
          aria-pressed={to_string(@mode == "plan")}
        >
          Plan mode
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
          <.link patch={@plugins_path} class="cc-icon-btn" aria-label="Plugins">
            <.cc_icon name={:plus} />
          </.link>
          <select class="cc-provider" name="provider" aria-label="Model">
            <option :for={{name, value} <- @providers} value={value} selected={value == @provider}>
              {name}
            </option>
          </select>
          <button
            :if={!@running}
            type="submit"
            class="cc-send"
            aria-label="Send"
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
      <button type="button" class="cc-pill" phx-click="toggle_mode">Plan new idea</button>
      <button type="button" class="cc-pill" data-cc-command="Explain how this repository is laid out">
        Explain this repository
      </button>
      <button type="button" class="cc-pill" data-cc-command="/help ">Show commands</button>
      <.link patch={@plugins_path} class="cc-pill">Add plugins</.link>
    </div>
    """
  end

  # --- helpers -------------------------------------------------------------

  defp label(activity), do: Transcript.activity_label(activity)

  defp tool_status("not_executed"), do: "not run"
  defp tool_status(status), do: status

  defp pending_text(text) do
    case Commands.parse_expanded(text) do
      {:ok, %{token: token, args: args}} -> String.trim_trailing("/#{token} #{args}")
      :error -> text
    end
  end

  # The first string argument (by key order) on one line.
  defp args_summary(args) when is_map(args) do
    args
    |> Enum.sort()
    |> Enum.find_value("", fn
      {_key, value} when is_binary(value) -> one_line(value)
      _ -> nil
    end)
  end

  defp args_summary(_), do: ""

  defp one_line(value) do
    # Cut before collapsing whitespace: an argument can be a whole file.
    {head, _cut?} = clip(value, @summary_limit * 4)
    line = head |> String.split() |> Enum.join(" ") |> visible()

    case clip(line, @summary_limit) do
      {line, false} -> line
      _ -> elem(clip(line, @summary_limit - byte_size("…")), 0) <> "…"
    end
  end

  defp pretty(args), do: Jason.encode!(args, pretty: true)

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
  defp icon_path(:plugins), do: "M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM17 14v6M14 17h6"
  defp icon_path(:console), do: "M4 5h16v14H4zM7 9l3 3-3 3M13 15h4"

  defp icon_path(:theme),
    do: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 3v18M12 8h6M12 12h9M12 16h6"

  defp icon_path(:dots), do: "M5 12h.01M12 12h.01M19 12h.01"
  defp icon_path(:plus), do: "M12 5v14M5 12h14"
  defp icon_path(:send), do: "M12 19V5M6 11l6-6 6 6"
  defp icon_path(:stop), do: "M7 7h10v10H7z"
end
