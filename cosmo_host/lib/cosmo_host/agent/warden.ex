# Origin: wanda
defmodule CosmoHost.Agent.Warden do
  @moduledoc """
  A session that is given up stays down: the decision is a `gave_up` record in
  its journal, so a restart of the host does not forget it, and only `revive/2`
  (a `revived` record) starts it again. `CosmoHost.Agent.Reviver` counts the
  failures and does the giving up.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Reviver}

  @doc "Whether the session was given up and not revived since."
  @spec gave_up?([map()]) :: boolean()
  def gave_up?(records) do
    Enum.reduce(records, false, fn
      %{"kind" => "gave_up"}, _ -> true
      %{"kind" => "revived"}, _ -> false
      _record, gave_up -> gave_up
    end)
  end

  @doc "Appends a `gave_up` or `revived` record to a session that is not running."
  @spec record(module(), String.t(), String.t()) :: :ok | {:error, term()}
  def record(journal, id, kind) do
    with {:ok, records} <- load(journal, id) do
      last = List.last(records)

      entry = %{
        "kind" => kind,
        "seq" => Enum.reduce(records, 0, &max(&1["seq"], &2)) + 1,
        "turn" => last["turn"] || 0,
        "at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }

      result = journal.append(id, [entry])
      # The writer lease is this process's until it says otherwise.
      if journal in [Journal.File, Journal.Tee], do: Journal.File.close(id)
      result
    end
  rescue
    _ -> {:error, :corrupt_journal}
  end

  @doc """
  The operator's way back for a session that was given up. Takes the options of
  `CosmoHost.Agent.revive/2`.
  """
  @spec revive(String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def revive(id, opts \\ []) do
    journal = opts[:journal] || Journal.default()

    # One revival at a time: a second one finds the session revived, and does not
    # number a record beside the one the started session is about to write.
    :global.trans(
      {{__MODULE__, id}, self()},
      fn ->
        with :ok <- Reviver.forget(id),
             {:ok, records} <- load(journal, id),
             :ok <- if(gave_up?(records), do: record(journal, id, "revived"), else: :ok) do
          Agent.revive(id, opts)
        end
      end,
      [node()]
    )
  end

  defp load(journal, id) do
    case journal.load(id) do
      {:ok, []} -> {:error, :not_found}
      result -> result
    end
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
