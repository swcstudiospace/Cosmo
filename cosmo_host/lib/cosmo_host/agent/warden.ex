# Origin: wanda
defmodule CosmoHost.Agent.Warden do
  @moduledoc """
  A session that is given up stays down: the decision is a `gave_up` record in
  its journal, so a restart of the host does not forget it, and only `revive/2`
  (a `revived` record) starts it again. `CosmoHost.Agent.Reviver` counts the
  failures and does the giving up.

  What is written to a session that is not running goes through here, under one
  lock for each session; `CosmoHost.Agent.revive/2` starts it under the same one,
  and `CosmoHost.Agent.subscribe_writes/0` hears of each write.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Provider, Reviver, Session}

  @doc "Whether the session was given up and not revived since."
  @spec gave_up?([map()]) :: boolean()
  def gave_up?(records) do
    Enum.reduce(records, false, fn
      %{"kind" => "gave_up"}, _ -> true
      %{"kind" => "revived"}, _ -> false
      _record, gave_up -> gave_up
    end)
  end

  @doc "Whether the session was halted and not resumed since."
  @spec halted?([map()]) :: boolean()
  def halted?(records) do
    Enum.reduce(records, false, fn
      %{"kind" => "halted"}, _ -> true
      %{"kind" => "resumed"}, _ -> false
      _record, halted -> halted
    end)
  end

  @doc "Run `fun` while no one else writes to the stopped session."
  @spec locked(String.t(), (-> result)) :: result when result: term()
  def locked(id, fun), do: :global.trans({{__MODULE__, id}, self()}, fun, [node()])

  @doc "The operator's repair of a damaged journal, by the journal's `repair/1`."
  @spec repair(module(), String.t()) :: {:ok, %{String.t() => term()}} | {:error, term()}
  def repair(journal, id) do
    locked(id, fn ->
      with {:ok, _report} = repaired <- journal.repair(id) do
        Agent.written(id)
        repaired
      end
    end)
  end

  @doc "Appends a record of `kind` to a session that is not running."
  @spec record(module(), String.t(), String.t(), map()) :: :ok | {:error, term()}
  def record(journal, id, kind, fields \\ %{}),
    do: append(journal, id, fn _records -> [Map.put(fields, "kind", kind)] end)

  @doc """
  End the unfinished turn of a session that is not running, without running
  anything of it: the process that takes it up closes it. Option `:journal`.
  """
  @spec cancel(String.t(), keyword()) :: :ok | {:error, term()}
  def cancel(id, opts \\ []) do
    journal = opts[:journal] || Journal.default()
    locked(id, fn -> cancel_open_turn(journal, id) end)
  end

  @doc """
  Halt a session that is not running, and with `drop?` withdraw its queued
  inputs. Call it under `locked/2`.
  """
  @spec halt(String.t(), boolean()) :: :ok | {:error, term()}
  def halt(id, drop?) do
    append(Journal.default(), id, fn records ->
      turn = Reviver.open_turn(records)
      if turn, do: cancel_dispatch(records)

      cancel =
        if turn && not Enum.any?(records, &(&1["kind"] == "cancel" and &1["turn"] == turn)),
          do: [%{"kind" => "cancel", "turn" => turn}],
          else: []

      withdrawn =
        if drop?,
          do: Enum.map(Reviver.queued(records), &%{"kind" => "withdrawn", "id" => &1["id"]}),
          else: []

      halted = if halted?(records), do: [], else: [%{"kind" => "halted"}]
      halted ++ cancel ++ withdrawn
    end)
  end

  @doc """
  The operator's way back for a session that was given up. Takes the options of
  `CosmoHost.Agent.revive/2`, and `:abandon_turn` to end the unfinished turn
  instead of taking it up.
  """
  @spec revive(String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def revive(id, opts \\ []) do
    {abandon?, opts} = Keyword.pop(opts, :abandon_turn, false)
    journal = opts[:journal] || Journal.default()

    # One revival at a time: a second one finds the session revived, and does not
    # number a record beside the one the started session is about to write.
    locked(id, fn ->
      with :ok <- Reviver.forget(id),
           {:ok, records} <- load(journal, id),
           :ok <- if(abandon?, do: abandon(journal, id), else: :ok),
           :ok <- if(gave_up?(records), do: record(journal, id, "revived"), else: :ok) do
        Agent.start_stopped(id, opts)
      end
    end)
  end

  defp abandon(journal, id) do
    case cancel_open_turn(journal, id) do
      {:error, :not_running} -> :ok
      result -> result
    end
  end

  # A running session numbers its own records: nothing is written beside it.
  defp cancel_open_turn(journal, id) do
    if Agent.whereis(id) do
      {:error, :running}
    else
      append(journal, id, fn records ->
        case Reviver.open_turn(records) do
          nil ->
            {:error, :not_running}

          turn ->
            cancel_dispatch(records)
            [%{"kind" => "cancel", "turn" => turn}]
        end
      end)
    end
  end

  # A turn ended here has no waiter to cancel its dispatch: left alone it holds
  # a bridge slot. Not waited for, the bridge may be slow.
  defp cancel_dispatch(records) do
    with %{"id" => id, "provider" => name} when is_binary(name) <-
           Session.unsettled_dispatch(Enum.reverse(records)),
         {:ok, provider} <- Provider.resolve(name) do
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        provider.cancel_dispatch(id, "cancelled by the host")
      end)
    end
  end

  # `entries` is given the journal and answers what to add to it.
  defp append(journal, id, entries) do
    with {:ok, records} <- load(journal, id),
         [_ | _] = added <- entries.(records) do
      first = Enum.reduce(records, 0, &max(&1["seq"], &2)) + 1
      stamp = %{"turn" => List.last(records)["turn"] || 0, "at" => now()}

      added =
        Enum.with_index(added, fn entry, at ->
          stamp |> Map.merge(entry) |> Map.put("seq", first + at)
        end)

      result = journal.append(id, added)
      # The writer lease is this process's until it says otherwise.
      if journal in [Journal.File, Journal.Tee], do: Journal.File.close(id)
      Agent.written(id)
      result
    else
      [] -> :ok
      {:error, _} = error -> error
    end
  rescue
    _ -> {:error, :corrupt_journal}
  end

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())

  defp load(journal, id) do
    case journal.load(id) do
      {:ok, []} -> {:error, :not_found}
      result -> result
    end
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
