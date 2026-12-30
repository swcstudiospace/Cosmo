defmodule CosmoHost.Agent.Journal.Audit do
  @moduledoc """
  Copies the frames of the disk journals to the ledger. How far each one got is
  kept beside it (`Journal.File.ack/1`), so what an outage or a restart held
  back is sent later; at start every journal is looked at. A frame sent twice
  writes the same receipts. A session that fails waits for its own retry and
  holds no other back.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent.{Journal, Redact}
  alias CosmoHost.Continuum.Ledger

  @retry {250, 30_000}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The session has new entries. Never blocks."
  @spec dirty(String.t()) :: :ok
  def dirty(session_id), do: GenServer.cast(__MODULE__, {:dirty, session_id})

  @doc "Sends everything that waits now; the first failure is returned."
  @spec flush() :: :ok | {:error, term()}
  def flush, do: GenServer.call(__MODULE__, :flush, :infinity)

  @impl true
  def init(_opts) do
    state = %{
      queue: :queue.new(),
      queued: MapSet.new(),
      sending: false,
      # Failures in a row, and the retry timer, of the sessions that fail.
      failures: %{},
      waiting: %{}
    }

    {:ok, state, {:continue, :catch_up}}
  end

  @impl true
  def handle_continue(:catch_up, state), do: {:noreply, catch_up(state, 0)}

  @impl true
  def handle_cast({:dirty, id}, state) do
    if Ledger.enabled?() and not is_map_key(state.waiting, id),
      do: {:noreply, state |> enqueue(id) |> schedule()},
      else: {:noreply, state}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    state =
      Enum.reduce(state.waiting, %{state | waiting: %{}}, fn {id, timer}, state ->
        Process.cancel_timer(timer)
        enqueue(state, id)
      end)

    {result, state} = drain(state, MapSet.size(state.queued))
    {:reply, result, schedule(state)}
  end

  # One session at a time, so that a call or a cast is not kept waiting long.
  @impl true
  def handle_info(:send, state) do
    {_result, state} = step(%{state | sending: false})
    {:noreply, schedule(state)}
  end

  def handle_info({:catch_up, failures}, state), do: {:noreply, catch_up(state, failures)}

  def handle_info({:retry, id}, state) do
    case Map.pop(state.waiting, id) do
      {nil, _} -> {:noreply, state}
      {_timer, waiting} -> {:noreply, %{state | waiting: waiting} |> enqueue(id) |> schedule()}
    end
  end

  # Looks at every journal: a session that is not appended to again is named by
  # nothing else.
  defp catch_up(state, failures) do
    with true <- Ledger.enabled?(),
         {:ok, ids} <- Journal.File.sessions() do
      ids |> Enum.reduce(state, &enqueue(&2, &1)) |> schedule()
    else
      false ->
        state

      {:error, reason} ->
        if failures == 0,
          do: Logger.warning("agent journal: not listed for the ledger: #{inspect(reason)}")

        Process.send_after(self(), {:catch_up, failures + 1}, delay(failures))
        state
    end
  end

  defp delay(failures) do
    {first, longest} = @retry
    min(first * Integer.pow(2, min(failures, 16)), longest)
  end

  defp drain(state, 0), do: {:ok, state}

  defp drain(state, left) do
    case step(state) do
      {:ok, state} -> drain(state, left - 1)
      failed -> failed
    end
  end

  defp step(state) do
    case :queue.out(state.queue) do
      {:empty, _} ->
        {:ok, state}

      {{:value, id}, queue} ->
        state = %{state | queue: queue, queued: MapSet.delete(state.queued, id)}

        case copy(id) do
          :ok -> {:ok, %{state | failures: Map.delete(state.failures, id)}}
          {:error, reason} = error -> {error, retry_later(state, id, reason)}
        end
    end
  end

  defp retry_later(state, id, reason) do
    failures = Map.get(state.failures, id, 0)

    if failures == 0,
      do: Logger.warning("agent #{id}: not copied to the ledger: #{inspect(reason)}")

    timer = Process.send_after(self(), {:retry, id}, delay(failures))
    state = put_in(state.waiting[id], timer)
    put_in(state.failures[id], failures + 1)
  end

  defp copy(id), do: copy(id, Journal.File.ack(id))

  defp copy(id, offset) do
    case Journal.File.frames_after(id, offset) do
      {:ok, frames} ->
        Enum.reduce_while(frames, :ok, fn {entries, next}, :ok ->
          with :ok <- Journal.Ledger.append(id, Enum.map(entries, &redacted/1)),
               :ok <- Journal.File.put_ack(id, next) do
            {:cont, :ok}
          else
            {:error, _} = error -> {:halt, error}
          end
        end)

      # The journal is shorter than what was copied: the old mark must not stay,
      # as a later append could end right on it.
      :reset when offset > 0 ->
        with :ok <- Journal.File.put_ack(id, 0), do: copy(id, 0)

      :reset ->
        :ok

      {:error, _} = error ->
        error
    end
  end

  # The ledger's copy holds no secrets and says which entries were changed; the
  # disk journal stays exact. The same entry always gives the same copy.
  defp redacted(entry) do
    # "decisions" is the host's, keyed by tool name: a tool named for secrets
    # would have its decision masked, and the session could not be revived.
    masked = entry |> Redact.deep() |> Map.merge(Map.take(entry, ["decisions"]))
    if masked == entry, do: entry, else: Map.put(masked, "redacted", true)
  end

  defp enqueue(state, id) do
    if MapSet.member?(state.queued, id),
      do: state,
      else: %{state | queue: :queue.in(id, state.queue), queued: MapSet.put(state.queued, id)}
  end

  defp schedule(%{sending: false} = state) do
    if :queue.is_empty(state.queue) do
      state
    else
      send(self(), :send)
      %{state | sending: true}
    end
  end

  defp schedule(state), do: state
end
