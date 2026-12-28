# Origin: wanda
defmodule CosmoHost.Agent.Recovery do
  @moduledoc """
  At boot, takes up the sessions that were interrupted: a journal with work
  pending whose last record is within `:agent_recover_within_ms` (24 h). Child
  sessions and sessions given up are left alone, as is a journal that cannot be
  read. Sessions are started one at a time with `:agent_recover_every_ms`
  between them. A journal that does not answer (the ledger may come up after
  the host) is asked again.
  """

  use Task, restart: :transient

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Reviver, Warden}
  alias CosmoHost.Continuum.Ledger

  require Logger

  @within_ms 86_400_000
  @every_ms 200
  # Rounds before a source or session that never answers is left for the next boot.
  @rounds 10

  @spec start_link(keyword()) :: {:ok, pid()}
  def start_link(opts), do: Task.start_link(__MODULE__, :run, [opts])

  @doc """
  One pass over the journal. `opts` may name the `:journal` and the other
  options of `CosmoHost.Agent.revive/2`.
  """
  @spec run(keyword()) :: :ok
  def run(opts \\ []) do
    journal = opts[:journal] || Journal.default()
    rounds = Application.get_env(:cosmo_host, :agent_recovery_rounds, @rounds)

    take_up_all(sources(journal), MapSet.new(), [], journal, opts, 0, rounds)
  end

  # A round lists the sources not yet listed, takes up what they name and asks
  # again for the sessions that did not answer, so that neither a source nor a
  # session that stays unreadable keeps another from being taken up. Retries are
  # bounded: an answer that never comes must not keep the boot task alive for ever.
  defp take_up_all(sources, seen, unanswered, journal, opts, failures, rounds) do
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

    cond do
      unlisted == [] and unanswered == [] ->
        :ok

      failures + 1 >= rounds ->
        Logger.error(
          "agent recovery: giving up after #{rounds} rounds: #{length(unlisted)} source(s) " <>
            "and #{length(unanswered)} session(s) did not answer"
        )

        :ok

      true ->
        wait(failures)
        take_up_all(unlisted, seen, unanswered, journal, opts, failures + 1, rounds)
    end
  end

  # The disk is read first, and does not wait for the ledger.
  defp sources(Journal.Tee),
    do: [Journal.File] ++ if(Ledger.enabled?(), do: [Journal.Ledger], else: [])

  defp sources(journal), do: [journal]

  # A ledger that hangs must not stop the rounds.
  defp list(Journal.Ledger), do: Journal.Tee.ledger_sessions()
  defp list(source), do: source.sessions()

  # The sessions whose journal did not answer.
  defp take_up(ids, journal, opts) do
    Enum.filter(ids, fn id ->
      case attempt(fn -> journal.load(id) end) do
        {:ok, records} ->
          case safe(fn -> interrupted?(records) end) do
            {:ok, true} ->
              case safe(fn -> start(id, opts) end) do
                {:ok, :ok} ->
                  :ok

                {:error, reason} ->
                  Logger.warning("agent #{id}: could not be taken up: #{inspect(reason)}")
              end

              false

            {:ok, false} ->
              false

            {:error, reason} ->
              Logger.warning(
                "agent #{id}: not taken up: its journal cannot be read: #{inspect(reason)}"
              )

              false
          end

        {:error, :corrupt_journal} ->
          Logger.warning("agent #{id}: not taken up: its journal cannot be read")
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

  # A broken record must not take the whole recovery task down with it.
  defp safe(read) do
    {:ok, read.()}
  rescue
    _ -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end

  defp interrupted?(records) do
    # A child is left stopped: after a restart no parent waits for it.
    Reviver.unfinished?(records) and not child?(records) and not Warden.gave_up?(records) and
      recent?(records)
  end

  defp child?(records) do
    case records |> Enum.filter(&(&1["kind"] == "session")) |> List.last() do
      %{"kind_of" => "child"} -> true
      _ -> false
    end
  end

  defp recent?(records) do
    within = Application.get_env(:cosmo_host, :agent_recover_within_ms, @within_ms)
    now = DateTime.utc_now()
    since = DateTime.add(now, -within, :millisecond)

    # A stray future timestamp from an old release does not make old work recent.
    records
    |> Enum.flat_map(fn record ->
      with %{"at" => at} when is_binary(at) <- record,
           {:ok, time, _} <- DateTime.from_iso8601(at),
           true <- DateTime.compare(time, now) != :gt do
        [time]
      else
        _ -> []
      end
    end)
    |> Enum.any?(&(DateTime.compare(&1, since) != :lt))
  end

  defp start(id, opts) do
    case Agent.revive(id, Keyword.take(opts, [:journal, :provider, :graph, :tools, :hooks])) do
      {:ok, _pid} -> :ok
      {:error, reason} -> Logger.warning("agent #{id}: not taken up: #{inspect(reason)}")
    end

    Process.sleep(Application.get_env(:cosmo_host, :agent_recover_every_ms, @every_ms))
  end

  defp wait(failures) do
    {first, longest} = Application.get_env(:cosmo_host, :agent_revive_ms, {250, 30_000})
    Process.sleep(min(first * Integer.pow(2, min(failures, 16)), longest))
  end
end
