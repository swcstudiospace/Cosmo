defmodule CosmoHostWeb.BoardDetailLive do
  @moduledoc """
  One task of the read-only board at `/console/board/:id`: waves, tool
  calls by wave then session, the thread with its receipts and the chain
  verdict. It writes nothing and reloads on board notices for its task.
  All imported text is rendered through HEEx interpolation, which
  escapes it.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.BoardComponents
  import CosmoHostWeb.ConsoleComponents, only: [error_panel: 1]

  alias CosmoHost.Board
  alias CosmoHost.Board.Flow

  # Display cap per section: import bounds rows, and the page never renders
  # an unbounded thread. The thread and the call tree keep the newest rows.
  # Chain verification still covers all rows.
  @limit 200

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Flow.subscribe()

    {:ok, assign(socket, :active, :board)}
  end

  @impl true
  def handle_params(%{"id" => param}, _uri, socket) do
    id =
      case Integer.parse(param) do
        {id, ""} -> id
        _ -> nil
      end

    {:noreply, socket |> assign(:id, id) |> load()}
  end

  # A nil task id (a finished import) may have changed any task.
  @impl true
  def handle_info({:board, _entity, _verb, task_id}, socket) do
    if task_id in [nil, socket.assigns.id],
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  defp load(%{assigns: %{id: nil}} = socket), do: fail(socket, "no such task")

  defp load(%{assigns: %{id: id}} = socket) do
    case Board.get_task(id) do
      {:ok, detail} ->
        {groups, hidden_calls} = cap_groups(detail.call_groups)

        assign(socket,
          page_title: "##{id} · Cosmo Console",
          error: nil,
          task: detail.task,
          chain: detail.chain,
          waves: Enum.take(detail.waves, @limit),
          wave_count: length(detail.waves),
          entries: Enum.take(detail.entries, -@limit),
          entry_count: length(detail.entries),
          groups: groups,
          hidden_calls: hidden_calls,
          stamp: read_stamp()
        )

      {:error, :not_found} ->
        fail(socket, "no such task")

      {:error, reason} ->
        fail(socket, explain(reason))
    end
  end

  defp fail(socket, reason),
    do: assign(socket, page_title: "Board · Cosmo Console", error: reason, task: nil)

  # The newest @limit calls by id across all groups, shown in tree order.
  # Every group stays, and its totals and error counts cover every call.
  defp cap_groups(groups) do
    ids = for group <- groups, session <- group.sessions, call <- session.calls, do: call.id

    case ids |> Enum.sort(:desc) |> Enum.drop(@limit) do
      [] ->
        {groups, 0}

      [newest_hidden | _] = hidden ->
        shown =
          for group <- groups do
            sessions =
              for session <- group.sessions,
                  calls = Enum.filter(session.calls, &(&1.id > newest_hidden)),
                  calls != [],
                  do: %{session | calls: calls}

            %{group | sessions: sessions}
          end

        {shown, length(hidden)}
    end
  end

  # Before the first import the ledger has no board tables.
  defp explain(reason) when is_binary(reason) do
    if reason =~ "Unknown table",
      do: "nothing imported yet: run `mix board.import` (priv/board/parity_check.md)",
      else: reason
  end

  defp explain(reason), do: reason

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :limit, @limit)

    ~H"""
    <h1>Board</h1>
    <p><.link id="back-to-board" navigate="/console/board">← all tasks</.link></p>
    <.error_panel :if={@error} title="Board unavailable" reason={@error} />

    <section :if={@task} id="task-detail">
      <h2>#{@task.id} {@task.title}</h2>
      <.mirror_stamp stamp={@stamp} />
      <p>
        <.status_badge status={@task.status.status} />
        <.liveness_badge liveness={@task.liveness} />
        {@task.status.status_line}
      </p>
      <p :if={@task.current_activity} id="current-activity" class="cx-node-detail">
        Running {@task.current_activity.tool_name}: {@task.current_activity.summary}
      </p>
      <p class="cx-node-meta">Last activity {@task.last_activity_at}</p>
      <p id="chain-verdict">{chain_line(@chain)}</p>

      <h3>Waves</h3>
      <p :if={@wave_count > @limit} id="waves-hidden">
        Showing first {@limit} of {@wave_count} waves; {@wave_count - @limit} hidden.
      </p>
      <div :for={wave <- @waves} id={"wave-#{wave.id}"} class="cx-node">
        <div class="cx-node-head">
          <span>Wave {wave.position} — {wave.title}</span>
          <.status_badge status={wave.status} />
        </div>
        <div class="cx-node-detail">{wave.detail}</div>
      </div>

      <h3>Tool calls</h3>
      <p :if={@groups == []}>No tool calls.</p>
      <p :if={@hidden_calls > 0} id="calls-hidden">
        {@hidden_calls} calls hidden; at most {@limit} are shown.
      </p>
      <div :for={{group, index} <- Enum.with_index(@groups)} id={"group-#{index}"} class="cx-node">
        <div class="cx-node-head">
          <span>{group.label}</span>
          <span>{counts(group.total, group.errors)}</span>
        </div>
        <div class="cx-node-meta">{group.sub}</div>
        <div :for={session <- group.sessions}>
          <div class="cx-node-detail">{session.label}</div>
          <ul>
            <li :for={call <- session.calls} id={"call-#{index}-#{call.id}"}>
              #{call.id} {call.tool_name} {call.tool_status} — {call.call_summary || call.body}
            </li>
          </ul>
        </div>
      </div>

      <h3>Thread</h3>
      <p :if={@entry_count > @limit} id="entries-hidden">
        Showing latest {@limit} of {@entry_count} thread entries; {@entry_count - @limit} earlier hidden.
      </p>
      <.entry :for={entry <- @entries} entry={entry} />
    </section>
    """
  end

  defp counts(total, 0), do: "#{total} calls"
  defp counts(total, errors), do: "#{total} calls, #{errors} failed"

  defp chain_line(%{ok: true, entries_checked: n}), do: "Chain verified (#{n} entries)"
  defp chain_line(%{reason: "no-chain"}), do: "No audit chain on this task"

  defp chain_line(%{reason: reason, first_mismatch_entry_id: id}),
    do: "Chain FAILED: #{reason} at entry ##{id}"
end
