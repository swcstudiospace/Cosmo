defmodule CosmoHost.Agent.Curator do
  @moduledoc """
  Library maintenance between turns: once a week, propose retiring forged
  artefacts that measure badly or have gone unused for 90 days. It only opens
  the forge's retire gate — the operator decides, and archiving is restorable.
  The first run waits a full week, so a fresh install proposes nothing early.
  """

  use GenServer

  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.Forge
  alias CosmoHost.Learning.Efficacy

  require Logger

  @every_ms 7 * 24 * 60 * 60 * 1_000
  @stale_seconds 90 * 24 * 60 * 60
  @max_per_run 5

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  One pass: the retire proposals made, at most five. `deps` supplies
  `:registry`, `:efficacy` and `:retire`.
  """
  @spec curate(map(), DateTime.t()) :: [{map(), String.t()}]
  def curate(deps, now) do
    case deps.registry.() do
      {:ok, rows} ->
        rows
        |> Stream.filter(&(&1["state"] in ["shadow", "promoted"]))
        |> Stream.flat_map(&proposal(&1, deps, now))
        # A row already waiting at its gate is refused and takes no place.
        |> Stream.filter(&retire?(&1, deps))
        |> Enum.take(@max_per_run)

      {:error, reason} ->
        Logger.debug("curator: registry unavailable: #{inspect(reason, limit: 10)}")
        []
    end
  end

  defp proposal(row, deps, now) do
    record =
      case deps.efficacy.(row["artefact_kind"], row["artefact_id"], row["version"]) do
        {:ok, record} -> record
        _ -> nil
      end

    cond do
      record && Efficacy.lifecycle(record) == "retire-candidate" ->
        mean = Float.round(Efficacy.mean(record), 2)
        [{row, "curator: measured mean #{mean} over #{record["n"]} uses"}]

      row["state"] == "promoted" and stale?(record["last_used_at"] || row["registered_at"], now) ->
        [{row, "curator: unused for 90 days"}]

      true ->
        []
    end
  end

  defp stale?(at, now) do
    case is_binary(at) && DateTime.from_iso8601(at) do
      {:ok, used, _} -> DateTime.diff(now, used) > @stale_seconds
      _ -> false
    end
  end

  defp retire?({row, reason}, deps) do
    case deps.retire.(row["graph_id"], reason: reason) do
      {done, _} when done in [:ok, :gated] ->
        true

      {:error, why} ->
        Logger.debug("curator: #{row["artefact_id"]} not proposed: #{inspect(why, limit: 10)}")
        false

      {:refused, why} ->
        Logger.debug("curator: #{row["artefact_id"]} refused: #{inspect(why, limit: 10)}")
        false
    end
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(opts) do
    state = %{
      every: Keyword.get(opts, :every_ms, @every_ms),
      store: Keyword.get_lazy(opts, :store, &Store.default/0),
      deps: %{
        registry: &Forge.Store.list_registry/0,
        efficacy: &CosmoHost.Learning.Store.fetch_efficacy/3,
        retire: &Forge.retire/2
      }
    }

    {:ok, state, {:continue, :schedule}}
  end

  @impl true
  def handle_continue(:schedule, state) do
    due =
      case state.store.all("curator") do
        {:ok, [%{"at" => at} | _]} ->
          {:ok, last, _} = DateTime.from_iso8601(at)
          max(state.every - DateTime.diff(DateTime.utc_now(), last, :millisecond), 0)

        _ ->
          record_run(state)
          state.every
      end

    Process.send_after(self(), :curate, due)
    {:noreply, state}
  end

  @impl true
  def handle_info(:curate, state) do
    # Recorded first: a run that fails part-way waits for the next one.
    record_run(state)

    for {row, reason} <- curate(state.deps, DateTime.utc_now()) do
      Logger.info("curator: proposed retiring #{row["artefact_id"]} (#{reason})")
    end

    Process.send_after(self(), :curate, state.every)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp record_run(state) do
    at = DateTime.to_iso8601(DateTime.utc_now())

    with {:error, reason} <- state.store.put("curator", "last-run", %{"at" => at}) do
      Logger.warning("curator: run not recorded: #{inspect(reason, limit: 10)}")
    end
  end
end
