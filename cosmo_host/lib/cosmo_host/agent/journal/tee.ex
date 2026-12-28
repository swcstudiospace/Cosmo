defmodule CosmoHost.Agent.Journal.Tee do
  @moduledoc """
  The default journal: `CosmoHost.Agent.Journal.File`, with every frame copied
  to the ledger for audit by `CosmoHost.Agent.Journal.Audit`, beside the
  sessions, so that a ledger outage holds none of them.

  A session that only the ledger knows is read from it when it is loaded, and
  its history is written to disk then, so that appending never asks the ledger.
  Every read of the ledger has a time limit. What the ledger holds
  beyond the disk journal's last entry, as a release rolled back to writes only
  there, is appended to disk when the session is loaded, if the ledger answers
  within `:agent_catch_up_ms` (2 s). A ledger that does not answer in time
  fails the load closed, so entries only it holds are not skipped; a ledger that
  answers with an error is treated as holding nothing newer. Entries that cannot
  be written to disk fail the load, unless the disk itself is unusable and the
  ledger can hold them: a session without them would reuse their seqs.
  """

  @behaviour CosmoHost.Agent.Journal

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Journal.Audit
  alias CosmoHost.Continuum.Ledger

  require Logger

  @catch_up_ms 2_000
  # A whole history, or the list of them: `:agent_ledger_read_ms`.
  @read_ms 15_000
  # Entries per frame appended from the ledger, to stay under the frame limit.
  @catch_up_chunk 50

  @impl true
  def append(session_id, entries) do
    case Journal.File.append(session_id, entries) do
      :ok ->
        Audit.dirty(session_id)

      {:error, reason} = error ->
        # A disk that cannot be written leaves the ledger as the journal, as it
        # was before the disk journal became the default.
        if ledger_fallback?(reason),
          do: Journal.Ledger.append(session_id, entries),
          else: error
    end
  end

  @impl true
  def load(session_id) do
    case Journal.File.load(session_id) do
      {:ok, []} -> if Ledger.enabled?(), do: adopt(session_id), else: {:ok, []}
      {:ok, records} -> catch_up(session_id, records)
      other -> other
    end
  end

  @doc "The sessions the ledger knows, within `:agent_ledger_read_ms`."
  @spec ledger_sessions() :: {:ok, [String.t()]} | {:error, term()}
  def ledger_sessions, do: read_ledger(&Journal.Ledger.sessions/0)

  # The ledger not answering hides only the sessions that are nowhere else.
  @impl true
  def sessions do
    with {:ok, local} <- Journal.File.sessions() do
      {:ok, Enum.uniq(local ++ remote(&Journal.Ledger.sessions/0))}
    end
  end

  @impl true
  def search(query, limit) do
    with {:ok, local} <- Journal.File.search(query, limit) do
      hits =
        (local ++ remote(fn -> Journal.Ledger.search(query, limit) end))
        |> Enum.uniq_by(&{&1["session_id"], &1["seq"]})
        |> Enum.sort_by(&{&1["at"], &1["seq"]}, :desc)
        |> Enum.take(limit)

      {:ok, hits}
    end
  end

  # A ledger that does not answer in time fails the load closed: it may hold
  # records, such as a give-up, that the disk alone would miss. A ledger that
  # answers with an error has no newer records, so the session loads what the
  # disk has.
  defp catch_up(session_id, records) do
    if Ledger.enabled?() do
      case ask(session_id, List.last(records)["seq"]) do
        {:ok, [_ | _] = newer} ->
          one_writer(session_id, fn -> store(session_id, newer) end)

        {:ok, _none} ->
          {:ok, records}

        {:error, :timeout} = timeout ->
          Logger.warning("agent #{session_id}: the ledger did not answer in time")
          timeout

        {:error, reason} ->
          Logger.warning("agent #{session_id}: not caught up from the ledger: #{inspect(reason)}")
          {:ok, records}
      end
    else
      {:ok, records}
    end
  end

  # Only what the disk holds is returned: a writer handed more would number its
  # entries past a gap. The writer is held from the look at the journal to the
  # mark, so no other gets between. A journal that cannot be written is an error,
  # unless another has written these by now.
  defp store(session_id, newer) do
    held = Journal.File.hold(session_id)

    try do
      with {:ok, records} <- Journal.File.load(session_id) do
        last = List.last(records)["seq"]

        case {Enum.filter(newer, &(&1["seq"] > last)), held} do
          {[], _} -> {:ok, records}
          {missing, :ok} -> with :ok <- keep(session_id, missing), do: {:ok, records ++ missing}
          {_, error} -> error
        end
      end
    after
      if held == :ok, do: Journal.File.close(session_id)
    end
  end

  # Writes of what came from the ledger, one at a time for a session.
  defp one_writer(session_id, write),
    do: :global.trans({{__MODULE__, session_id}, self()}, write, [node()])

  defp ask(session_id, seq) do
    timeout = Application.get_env(:cosmo_host, :agent_catch_up_ms, @catch_up_ms)
    within(timeout, fn -> Journal.Ledger.load_after(session_id, seq) end)
  end

  defp read_ledger(read),
    do: within(Application.get_env(:cosmo_host, :agent_ledger_read_ms, @read_ms), read)

  # A ledger that hangs must not hold the caller, which may be a session starting.
  defp within(timeout, read) do
    task = Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, read)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, reason} -> {:error, reason}
      nil -> {:error, :timeout}
    end
  end

  defp keep(session_id, entries) do
    offset = Journal.File.ack(session_id)
    copied? = Journal.File.frames_after(session_id, offset) == {:ok, []}

    result =
      entries
      |> Enum.chunk_every(@catch_up_chunk)
      |> Enum.reduce_while(:ok, fn chunk, :ok ->
        case Journal.File.append(session_id, chunk) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)

    # What came from the ledger is not copied back to it, unless more was waiting.
    with :ok <- result,
         true <- copied?,
         {:ok, [_ | _] = frames} <- Journal.File.frames_after(session_id, offset) do
      {_entries, size} = List.last(frames)
      _ = Journal.File.put_ack(session_id, size)
    end

    result
  end

  defp remote(read) do
    with true <- Ledger.enabled?(),
         {:ok, found} <- read_ledger(read) do
      found
    else
      false ->
        []

      {:error, reason} ->
        Logger.warning("agent journal: the ledger was not read: #{inspect(reason)}")
        []
    end
  end

  # The history of a session that is only in the ledger, written to disk before
  # anything can be appended to it.
  defp adopt(session_id) do
    case read_ledger(fn -> Journal.Ledger.load(session_id) end) do
      {:ok, [_ | _] = history} ->
        case import_once(session_id, history) do
          {:error, reason} = error ->
            if ledger_fallback?(reason), do: {:ok, history}, else: error

          other ->
            other
        end

      other ->
        other
    end
  end

  # The disk journal could not keep the history; the ledger is still the journal.
  defp ledger_fallback?(reason),
    do:
      Ledger.enabled?() and
        reason in [
          :eacces,
          :eperm,
          :erofs,
          :enospc,
          :edquot,
          :eio,
          :enotdir,
          :eloop,
          :unsafe_path,
          :native_unavailable
        ]

  # One import at a time, and none over a journal that has entries by now: that
  # one is the history then. What came from the ledger is not copied back to it.
  defp import_once(session_id, history) do
    import = fn ->
      with {:ok, []} <- Journal.File.load(session_id),
           {:ok, size} <- Journal.File.import_history(session_id, history) do
        _ = Journal.File.put_ack(session_id, size)
        {:ok, history}
      end
    end

    one_writer(session_id, import)
  end
end
