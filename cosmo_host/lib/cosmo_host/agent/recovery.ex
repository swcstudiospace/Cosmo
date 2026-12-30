# Origin: wanda
defmodule CosmoHost.Agent.Recovery do
  @moduledoc """
  At boot, takes up the sessions that were interrupted: a journal with work
  pending, or a background job without an end, whose last record is within
  `:agent_recover_within_ms` (24 h); an older one is logged and left. Child
  sessions and sessions given up are left alone, as is a journal that cannot be
  read, which leaves an `agent.unreadable` receipt. Sessions are started one at
  a time with `:agent_recover_every_ms` between them. A journal that does not
  answer (the ledger may come up after the host) is asked again, as is a session
  whose start failed.
  """

  use Task, restart: :transient

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Reviver, Warden}
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Telemetry

  require Logger

  @within_ms 86_400_000
  @every_ms 200

  @spec start_link(keyword()) :: {:ok, pid()}
  def start_link(opts), do: Task.start_link(__MODULE__, :run, [opts])

  @doc """
  One pass over the journal. `opts` may name the `:journal` and the other
  options of `CosmoHost.Agent.revive/2`.
  """
  @spec run(keyword()) :: :ok
  def run(opts \\ []) do
    journal = opts[:journal] || Journal.default()

    take_up_all(sources(journal), MapSet.new(), [], journal, opts, 0)
  end

  # A round lists the sources not yet listed, takes up what they name and asks
  # again for the sessions that did not answer or did not start, so that neither
  # a source nor a session that stays unreadable keeps another from being taken up.
  defp take_up_all(sources, seen, unanswered, journal, opts, failures) do
    unanswered = take_up(unanswered, journal, opts)

    {unlisted, seen, unanswered} =
      Enum.reduce(sources, {[], seen, unanswered}, fn source, {unlisted, seen, unanswered} ->
        case attempt(fn -> list(source) end) do
          {:ok, ids} ->
            # A session in both journals is taken up once.
            ids = ids |> Enum.sort() |> Enum.reject(&MapSet.member?(seen, &1))
            {unlisted, Enum.into(ids, seen), unanswered ++ take_up(ids, journal, opts)}

          {:error, reason} ->
            Logger.warning("agent recovery: journal unavailable: #{inspect(reason)}")
            {unlisted ++ [source], seen, unanswered}
        end
      end)

    if unlisted == [] and unanswered == [] do
      :ok
    else
      wait(failures)
      take_up_all(unlisted, seen, unanswered, journal, opts, failures + 1)
    end
  end

  # The disk is read first, and does not wait for the ledger.
  defp sources(Journal.Tee),
    do: [Journal.File] ++ if(Ledger.enabled?(), do: [Journal.Ledger], else: [])

  defp sources(journal), do: [journal]

  # A ledger that hangs must not stop the rounds.
  defp list(Journal.Ledger), do: Journal.Tee.ledger_sessions()
  defp list(source), do: source.sessions()

  # The sessions to ask for again: no answer from the journal, or a failed start.
  defp take_up(ids, journal, opts) do
    Enum.filter(ids, fn id ->
      case attempt(fn -> journal.load(id) end) do
        {:ok, records} ->
          interrupted?(id, records) and not start(id, opts)

        {:error, :corrupt_journal} ->
          Logger.warning("agent #{id}: not taken up: its journal cannot be read")
          detail = "journal cannot be read"
          Telemetry.record_later("agent.unreadable", "corrupt", detail, "agent/" <> id)
          false

        {:error, reason} ->
          Logger.warning("agent #{id}: journal unavailable: #{inspect(reason)}")
          true
      end
    end)
  end

  defp attempt(read) do
    read.()
  rescue
    _ -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end

  defp interrupted?(id, records) do
    # A child is left stopped: after a restart no parent waits for it.
    pending? =
      (Reviver.unfinished?(records) or Reviver.open_jobs(records) != []) and
        not child?(records) and not Warden.gave_up?(records)

    cond do
      not pending? ->
        false

      recent?(records) ->
        true

      true ->
        Logger.warning("agent #{id}: left interrupted: older than the recovery window")
        false
    end
  end

  defp child?(records),
    do: match?(%{"kind_of" => "child"}, Enum.find(records, &(&1["kind"] == "session")))

  defp recent?(records) do
    within = Application.get_env(:cosmo_host, :agent_recover_within_ms, @within_ms)
    since = DateTime.add(DateTime.utc_now(), -within, :millisecond)

    Enum.any?(records, fn record ->
      with %{"at" => at} when is_binary(at) <- record,
           {:ok, time, _} <- DateTime.from_iso8601(at) do
        DateTime.compare(time, since) != :lt
      else
        _ -> false
      end
    end)
  end

  # Whether there is nothing more to try.
  defp start(id, opts) do
    settled? =
      case Agent.revive(id, Keyword.take(opts, [:journal, :provider, :graph, :tools, :hooks])) do
        {:ok, _pid} ->
          # A session that was running already hears of the jobs a restart lost.
          _ = Agent.reconcile_jobs(id)
          true

        {:error, reason} ->
          Logger.warning("agent #{id}: not taken up: #{inspect(reason)}")
          reason == :corrupt_journal or Reviver.permanent?(reason)
      end

    Process.sleep(Application.get_env(:cosmo_host, :agent_recover_every_ms, @every_ms))
    settled?
  end

  defp wait(failures) do
    {first, longest} = Application.get_env(:cosmo_host, :agent_revive_ms, {250, 30_000})
    Process.sleep(min(first * Integer.pow(2, min(failures, 16)), longest))
  end
end
