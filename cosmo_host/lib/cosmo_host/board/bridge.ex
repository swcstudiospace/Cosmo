defmodule CosmoHost.Board.Bridge do
  @moduledoc """
  Carries the operator's replies on a board task to the session linked to it
  (`board:<task id>`), as a follow-up input keyed by the entry, so that each
  reply is recorded once. Mirrored replies go as `runtime`: the mirror token
  has no operator authority.

  How far it has delivered is kept in `Scheduler.Store`, with the replies it
  could not deliver, so a reply written while it was down is delivered when it
  starts. Only the undelivered ones are tried again. The first start of all
  leaves out what was written before it: history is not replayed.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.Board
  alias CosmoHost.Board.{Flow, Ledger}

  @collection "board_bridge"
  @retry_ms 30_000

  @doc "Options: `:name`, `:retry_ms`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc "The session a task's replies go to, or nil."
  @spec linked(pos_integer()) :: String.t() | nil
  def linked(task_id), do: List.first(Agent.find_by_link("board:#{task_id}"))

  @impl true
  def init(opts) do
    started = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    :ok = Flow.subscribe()
    state = %{retry_ms: opts[:retry_ms] || @retry_ms, timer: nil, started: started}
    {:ok, state, {:continue, :deliver}}
  end

  @impl true
  def handle_continue(:deliver, state), do: {:noreply, deliver(state)}

  @impl true
  def handle_info({:board, :mirror, :imported, _}, state), do: {:noreply, deliver(state)}

  # Updates of agents are appended entries too: only a new reply is worth a pass.
  def handle_info({:board, :entry, :appended, task_id}, state) do
    with {:ok, %{"after" => after_id}} <- watermark(),
         {:ok, entries} <- Ledger.where(:entries, :task_id, task_id),
         false <- Enum.any?(entries, &reply_after?(&1, after_id)) do
      {:noreply, state}
    else
      _ -> {:noreply, deliver(state)}
    end
  end

  def handle_info({:board, _entity, _verb, _task_id}, state), do: {:noreply, state}
  def handle_info(:retry, state), do: {:noreply, deliver(%{state | timer: nil})}

  defp deliver(state) do
    case pass(state.started) do
      :ok ->
        state

      {:error, reason} ->
        Logger.warning("board bridge: not all replies delivered: #{inspect(reason)}")
        timer = state.timer || Process.send_after(self(), :retry, state.retry_ms)
        %{state | timer: timer}
    end
  end

  defp pass(started) do
    with {:ok, mark} <- watermark(),
         {:ok, entries} <- Ledger.all(:entries) do
      deliver_from(entries, mark || first_mark(entries, started), mark)
    end
  end

  # Not the newest entry: the first pass that works may come after new replies.
  defp first_mark(entries, started) do
    newest =
      Enum.reduce(entries, 0, fn entry, newest ->
        if before?(entry.created_at, started), do: max(entry.id, newest), else: newest
      end)

    %{"after" => newest}
  end

  defp before?(created_at, started) do
    {:ok, at, _offset} = DateTime.from_iso8601(created_at)
    DateTime.compare(at, started) == :lt
  end

  # The watermark passes every examined reply: one that was delivered is never
  # submitted again, to whichever session the task is linked to by then.
  defp deliver_from(entries, %{"after" => after_id} = mark, stored) do
    pending = Map.get(mark, "pending", [])

    {newest, failed, error} =
      entries
      |> Enum.filter(&(reply_after?(&1, after_id) or &1.id in pending))
      |> Enum.reduce({after_id, [], nil}, fn entry, {newest, failed, error} ->
        newest = max(entry.id, newest)

        case submit(entry) do
          :ok -> {newest, failed, error}
          {:error, reason} -> {newest, [entry.id | failed], error || reason}
        end
      end)

    next = %{"after" => newest, "pending" => Enum.reverse(failed)}

    with :ok <- if(next == stored, do: :ok, else: save(next)) do
      if error, do: {:error, error}, else: :ok
    end
  end

  defp reply_after?(entry, after_id), do: entry.kind == "reply" and entry.id > after_id

  defp submit(entry) do
    case linked(entry.task_id) do
      nil ->
        :ok

      id ->
        source = if Board.canonical() == :host, do: "operator", else: "runtime"

        case Agent.submit(id, entry.body, source: source, key: "in-board-#{entry.id}") do
          {:ok, _input} -> :ok
          {:error, :invalid_content} -> :ok
          {:error, _} = error -> error
        end
    end
  end

  defp watermark do
    with {:ok, records} <- Store.default().all(@collection) do
      case records do
        [mark] -> {:ok, mark}
        [] -> {:ok, nil}
      end
    end
  end

  defp save(mark), do: Store.default().put(@collection, "watermark", mark)
end
