defmodule CosmoHostWeb.BoardLive do
  @moduledoc """
  The read-only board (console migration T1): the mirrored task list at
  `/console/board`, and one task's waves, thread and chain verdict at
  `/console/board/:id`. It handles no events and writes nothing. All
  imported text is rendered through HEEx interpolation, which escapes it.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ConsoleComponents, only: [error_panel: 1]

  alias CosmoHost.Board

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:active, :board)
     |> assign(:page_title, "Board · Cosmo Console")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:tasks, [])
     |> assign(:detail, nil)
     |> assign(:error, nil)
     |> load(params["id"])}
  end

  defp load(socket, nil) do
    case Board.list_tasks() do
      {:ok, tasks} -> assign(socket, :tasks, tasks)
      {:error, reason} -> assign(socket, :error, explain(reason))
    end
  end

  defp load(socket, param) do
    with {id, ""} <- Integer.parse(param),
         {:ok, detail} <- Board.get_task(id) do
      assign(socket, :detail, detail)
    else
      {:error, reason} when reason != :not_found -> assign(socket, :error, explain(reason))
      _ -> assign(socket, :error, "no such task")
    end
  end

  # Before the first import the ledger has no board tables.
  defp explain(reason) when is_binary(reason) do
    if reason =~ "Unknown table",
      do: "nothing imported yet: run `mix board.import` (priv/board/parity_check.md)",
      else: reason
  end

  defp explain(reason), do: reason

  # Display caps (F-7): import bounds rows/fields, and the page never
  # renders an unbounded thread. Chain verification still covers all rows.
  @display_limit 200
  @task_limit 500

  @impl true
  def render(assigns) do
    tasks = Enum.take(assigns.tasks || [], @task_limit)
    waves = Enum.take((assigns.detail && assigns.detail.waves) || [], @display_limit)
    entries = Enum.take((assigns.detail && assigns.detail.entries) || [], @display_limit)

    assigns =
      assigns
      |> Map.put(:shown_tasks, tasks)
      |> Map.put(:shown_waves, waves)
      |> Map.put(:shown_entries, entries)

    # In the template `@name` is an assign, never the module attribute.
    assigns = Map.put(assigns, :display_limit, @display_limit)

    ~H"""
    <h1>Board</h1>
    <p>Read-only mirror. The Agent Tasks Space remains the record.</p>
    <.error_panel :if={@error} title="Board unavailable" reason={@error} />
    <p :if={@detail || @error}><.link patch="/console/board">← all tasks</.link></p>

    <section :if={!@detail && !@error}>
      <p :if={@tasks == []}>No tasks imported.</p>
      <div :for={task <- @shown_tasks} class="cx-node">
        <div class="cx-node-head">
          <.link patch={"/console/board/#{task.id}"}>#{task.id} {task.title}</.link>
          <span class="cx-badge">{task.status.status}</span>
        </div>
        <div class="cx-node-detail">{task.status.status_line}</div>
      </div>
    </section>

    <section :if={@detail}>
      <h2>#{@detail.task.id} {@detail.task.title}</h2>
      <p>
        <span class="cx-badge">{@detail.task.status.status}</span>
        {@detail.task.status.status_line}
      </p>
      <p id="chain-verdict">{chain_line(@detail.chain)}</p>

      <h3>Waves</h3>
      <div :for={wave <- @shown_waves} class="cx-node">
        <div class="cx-node-head">
          <span>Wave {wave.position} — {wave.title}</span>
          <span class="cx-badge">{wave.status}</span>
        </div>
        <div class="cx-node-detail">{wave.detail}</div>
      </div>

      <h3>Thread</h3>
      <p :if={length(@detail.entries) > @display_limit}>
        Showing first {@display_limit} of {length(@detail.entries)} thread entries.
      </p>
      <div :for={entry <- @shown_entries} class="cx-node">
        <div class="cx-node-head">
          <span>#{entry.id} {entry.kind} · {entry.author}</span>
          <span :if={entry.tool_name}>{entry.tool_name} {entry.tool_status}</span>
        </div>
        <div :if={entry.call_summary} class="cx-node-detail">{entry.call_summary}</div>
        <pre style="white-space: pre-wrap; overflow-wrap: anywhere">{entry.body}</pre>
        <div class="cx-node-meta">{entry.created_at}</div>
      </div>
    </section>
    """
  end

  defp chain_line(%{ok: true, entries_checked: n}), do: "Chain verified (#{n} entries)"
  defp chain_line(%{reason: "no-chain"}), do: "No audit chain on this task"

  defp chain_line(%{reason: reason, first_mismatch_entry_id: id}),
    do: "Chain FAILED: #{reason} at entry ##{id}"
end
