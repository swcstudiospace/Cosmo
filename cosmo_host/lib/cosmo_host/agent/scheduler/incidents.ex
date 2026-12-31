defmodule CosmoHost.Agent.Scheduler.Incidents do
  @moduledoc """
  Per-job incident records for the scheduler (A-10).

  Verification first, per the item's shape: the host's missed-run
  behaviour was read in `CosmoHost.Agent.Scheduler` before anything
  was built. Missed-run catch-up **exists** — an interval schedule
  whose instants passed while the scheduler was down or busy collapses
  them into one claim for the latest instant, with the missed count
  recorded on the occurrence; a cron schedule carries a `catch_up`
  policy (`:latest` by default, `:skip`, `:all`). Claims are durable
  before the prompt is submitted, so an instant fires at most once
  across restarts. None of that was rebuilt.

  What was absent is the incident record: when a catch-up collapsed
  missed runs, or a job failed in a row until it paused or failed for
  good, the only trace was a counter on the schedule and a telemetry
  note. There was no durable, queryable record of what happened to a
  job — the executions/incidents half of the source item (Hermes
  `cron/executions.py`, `cron/incidents.py`).

  This module is that record. Incidents live in the scheduler store
  under the `incidents` collection, one record per job, newest last,
  capped per job so a chronically failing job cannot grow its record
  without bound. Kinds:

  - `missed_catch_up` — a claim collapsed `missed` due occurrences
    into one firing (recorded once per claim, however many instants
    it collapsed: never a catch-up storm of records either);
  - `failure` — a firing's submission failed, with the failure count;
  - `paused` — a recurring job was paused at the failure limit;
  - `failed` — a one-shot job reached its terminal failed state.

  Recording is best-effort from the scheduler's side: an incident that
  cannot be stored is logged and dropped, never a reason to stop a
  schedule. `record/4` is a read-modify-write over the store's
  collection API (which offers no keyed read) and is not internally
  locked: callers must serialise it, as the one caller does — the
  scheduler is a single GenServer, so its notes cannot race each
  other.
  """

  require Logger

  @collection "incidents"
  @max_incidents 50

  @kinds ["missed_catch_up", "failure", "paused", "failed"]

  @doc "The incident kinds this module records."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "One incident entry, as stored."
  @spec entry(String.t(), map(), keyword()) :: map()
  def entry(kind, schedule, opts \\ []) when kind in @kinds do
    %{
      "kind" => kind,
      "job_id" => schedule["id"],
      "session_id" => schedule["session_id"],
      "at" => Keyword.get(opts, :at, System.system_time(:millisecond)),
      "detail" => Keyword.get(opts, :detail),
      "missed" => Keyword.get(opts, :missed),
      "failures" => Keyword.get(opts, :failures)
    }
  end

  @doc """
  Append an incident to the job's record in `store`. Returns `:ok` or
  `{:error, reason}`; the stored list is capped at the newest
  #{@max_incidents}.
  """
  @spec record(module(), map(), String.t(), keyword()) :: :ok | {:error, term()}
  def record(store, schedule, kind, opts \\ []) do
    id = schedule["id"]

    with {:ok, records} <- store.all(@collection) do
      current =
        case Enum.find(records, &(&1["job_id"] == id)) do
          nil -> %{"job_id" => id, "session_id" => schedule["session_id"], "incidents" => []}
          found -> found
        end

      incidents =
        Enum.take(current["incidents"] ++ [entry(kind, schedule, opts)], -@max_incidents)

      store.put(@collection, id, %{current | "incidents" => incidents})
    end
  end

  @doc "A job's incidents, oldest first; `[]` when it has none."
  @spec list(module(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def list(store, job_id) do
    with {:ok, records} <- store.all(@collection) do
      case Enum.find(records, &(&1["job_id"] == job_id)) do
        nil -> {:ok, []}
        found -> {:ok, found["incidents"]}
      end
    end
  end

  @doc "Every incident of one session's jobs, oldest first."
  @spec for_session(module(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def for_session(store, session_id) do
    with {:ok, records} <- store.all(@collection) do
      incidents =
        records
        |> Enum.filter(&(&1["session_id"] == session_id))
        |> Enum.flat_map(& &1["incidents"])
        |> Enum.sort_by(& &1["at"])

      {:ok, incidents}
    end
  end

  @doc """
  Record from the scheduler: best-effort, with the failure logged.
  The scheduler's own work never depends on the answer.
  """
  @spec note(module(), map(), String.t(), keyword()) :: :ok
  def note(store, schedule, kind, opts \\ []) do
    case record(store, schedule, kind, opts) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "agent scheduler: incident for #{schedule["id"]} not stored: #{inspect(reason)}"
        )

        :ok
    end
  end

  @doc "The store collection incidents live under."
  @spec collection() :: String.t()
  def collection, do: @collection
end
