defmodule CosmoHostWeb.BoardLive do
  @moduledoc """
  The read-only board at `/console/board`: the task list, the status-column
  view (`?view=board`) and the entry search (`?q=`, `?kind=`, `?tool=`).
  It writes nothing; its only event turns the search form into a patch, and
  a board notice reloads the page. A task opens on its own LiveView. All
  imported text is rendered through HEEx interpolation, which escapes it.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.BoardComponents
  import CosmoHostWeb.ConsoleComponents, only: [error_panel: 1]

  alias CosmoHost.Board
  alias CosmoHost.Board.Flow

  # Display cap (F-7): the page never renders an unbounded task list.
  @task_limit 500
  @search_limit 100

  @columns [
    {"waiting", "Waiting"},
    {"running", "Running"},
    {"blocked", "Blocked"},
    {"done", "Done"}
  ]
  @kinds ~w(prompt uplift tool_call update reply note status chain_genesis lane_action edit)
  @tool_statuses ~w(ok error running)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Flow.subscribe()

    {:ok,
     socket
     |> assign(:active, :board)
     |> assign(:page_title, "Board · Cosmo Console")
     |> assign(:columns, @columns)
     |> assign(:kinds, @kinds)
     |> assign(:tool_statuses, @tool_statuses)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:view, if(params["view"] == "board", do: "board", else: "list"))
     |> assign(:q, params |> text("q") |> String.trim())
     |> assign(:kind, text(params, "kind"))
     |> assign(:tool, text(params, "tool"))
     |> load()}
  end

  @impl true
  def handle_event("search", params, socket) do
    path =
      board_path(
        socket.assigns.view,
        params |> text("q") |> String.trim(),
        text(params, "kind"),
        text(params, "tool")
      )

    {:noreply, push_patch(socket, to: path)}
  end

  @impl true
  def handle_info({:board, _entity, _verb, _task_id}, socket), do: {:noreply, load(socket)}

  # A hand-written URL can make a parameter a list or a map.
  defp text(params, key) do
    case params[key] do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp board_path(view, q, kind, tool) do
    query =
      [view: view == "board" && "board", q: q, kind: kind, tool: tool]
      |> Enum.reject(fn {_key, value} -> value in [false, ""] end)

    ~p"/console/board?#{query}"
  end

  defp load(socket) do
    socket
    |> assign(tasks: [], task_count: 0, search: nil, stamp: nil, error: nil, invalid: false)
    |> read(socket.assigns.q)
  end

  defp read(socket, "") do
    case Board.list_tasks() do
      {:ok, tasks} ->
        assign(socket,
          tasks: Enum.take(tasks, @task_limit),
          task_count: length(tasks),
          stamp: read_stamp()
        )

      {:error, reason} ->
        assign(socket, :error, explain(reason))
    end
  end

  defp read(socket, q) do
    opts = [
      kind: presence(socket.assigns.kind),
      tool_status: presence(socket.assigns.tool),
      limit: @search_limit
    ]

    case Board.search_entries(q, opts) do
      {:ok, search} -> assign(socket, search: search, stamp: read_stamp())
      {:error, :invalid_input} -> assign(socket, invalid: true, stamp: read_stamp())
      {:error, reason} -> assign(socket, :error, explain(reason))
    end
  end

  defp presence(""), do: nil
  defp presence(value), do: value

  # Before the first import the ledger has no board tables.
  defp explain(reason) when is_binary(reason) do
    if reason =~ "Unknown table",
      do: "nothing imported yet: run `mix board.import` (priv/board/parity_check.md)",
      else: reason
  end

  defp explain(reason), do: reason

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <h1>Board</h1>
      <p class="cx-sub">Read-only mirror. The Agent Tasks Space remains the record.</p>
      <.error_panel :if={@error} title="Board unavailable" reason={@error} />

      <div :if={!@error}>
        <.mirror_stamp stamp={@stamp} />

        <p>
          <.link id="view-list" patch={board_path("list", "", "", "")}>List</.link>
          · <.link id="view-board" patch={board_path("board", "", "", "")}>Board</.link>
        </p>

        <form id="board-search" phx-submit="search" class="cx-propose">
          <input
            type="text"
            name="q"
            value={@q}
            maxlength="300"
            aria-label="Search entries"
            placeholder="Search bodies, call summaries and tool names…"
          />
          <select name="kind" aria-label="Filter by entry kind">
            <option value="">Any kind</option>
            <option :for={kind <- @kinds} value={kind} selected={kind == @kind}>{kind}</option>
          </select>
          <select name="tool" aria-label="Filter by tool status">
            <option value="">Any tool status</option>
            <option :for={status <- @tool_statuses} value={status} selected={status == @tool}>
              {status}
            </option>
          </select>
          <button type="submit" class="cx-btn">Search</button>
        </form>

        <%= cond do %>
          <% @invalid -> %>
            <p id="search-invalid">
              Search needs 1 to 300 characters and a known kind and tool status.
            </p>
          <% @search -> %>
            <.results search={@search} />
          <% true -> %>
            <p :if={@tasks == []}>No tasks imported.</p>
            <p :if={@task_count > length(@tasks)}>
              Showing first {length(@tasks)} of {@task_count} tasks.
            </p>
            <div :if={@view == "list"} id="task-list" class="cx-gates">
              <.task_card :for={task <- @tasks} task={task} />
            </div>
            <div :if={@view == "board"} id="task-board" class="cx-cards">
              <section :for={{status, label} <- @columns} id={"column-#{status}"}>
                <h2>{label} · {Enum.count(@tasks, &(&1.status.status == status))}</h2>
                <div class="cx-gates">
                  <.task_card
                    :for={task <- @tasks}
                    :if={task.status.status == status}
                    task={task}
                  />
                </div>
              </section>
            </div>
        <% end %>
      </div>
    </section>
    """
  end

  attr :task, :map, required: true

  defp task_card(assigns) do
    ~H"""
    <div id={"task-#{@task.id}"} class="cx-node">
      <div class="cx-node-head">
        <.link navigate={~p"/console/board/#{@task.id}"}>#{@task.id} {@task.title}</.link>
        <span>
          <.status_badge status={@task.status.status} />
          <.liveness_badge liveness={@task.liveness} />
        </span>
      </div>
      <div class="cx-node-detail">{@task.status.status_line}</div>
      <div class="cx-node-detail">{@task.prompt_preview}</div>
      <div :if={@task.current_activity} class="cx-node-detail">
        Running {@task.current_activity.tool_name}: {@task.current_activity.summary}
      </div>
      <div class="cx-node-meta">
        {@task.status.done}/{@task.status.total} waves · entries: {@task.entry_count} · replies: {@task.reply_count} · last activity {@task.last_activity_at}
      </div>
    </div>
    """
  end

  attr :search, :map, required: true

  defp results(assigns) do
    ~H"""
    <p id="search-total">
      Showing {length(@search.results)} of {@search.total} matching entries.
      <.link id="search-clear" patch={board_path("list", "", "", "")}>Clear search</.link>
    </p>
    <div class="cx-gates">
      <div :for={hit <- @search.results} id={"hit-#{hit.entry_id}"} class="cx-node">
        <div class="cx-node-head">
          <.link navigate={~p"/console/board/#{hit.task_id}"}>
            #{hit.task_id} {hit.task_title}
          </.link>
          <span>#{hit.entry_id} {hit.kind} {hit.tool_name} {hit.tool_status}</span>
        </div>
        <div class="cx-node-detail">{hit.excerpt}</div>
        <div class="cx-node-meta">matched {hit.matched_field} · {hit.created_at}</div>
      </div>
    </div>
    """
  end
end
