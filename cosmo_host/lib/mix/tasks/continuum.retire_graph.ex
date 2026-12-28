defmodule Mix.Tasks.Continuum.RetireGraph do
  @shortdoc "Record a continuum graph's retirement (owner disposition)"

  @moduledoc """
  Record one or more continuum graphs as retired in the ledger's
  append-only retirement journal (`continuum_graph_retirements`):

      mix continuum.retire_graph GRAPH_ID [GRAPH_ID ...] --authority "RULING" [--note "TEXT"]
      mix continuum.retire_graph --list

  A retirement is a disposition, not a deletion: the graph's
  transitions and snapshots stay exactly as they are, and the
  reconciler reports the graph under `retired_graphs` instead of
  holding its verdict on it. The authority (the ruling that ordered
  the retirement) is required and is recorded on the row.

  Idempotent: a graph already retired is reported and left alone.
  Requires the ledger to be enabled; the application is not started.

  Operator-plane surface: running this task requires a shell on the
  host, where the ledger's credentials live -- that access is the
  control. The authority string is the audit citation recorded for
  the ruling, not an authentication factor.
  """

  use Mix.Task

  alias CosmoHost.Continuum.Ledger

  @impl Mix.Task
  def run(args) do
    {opts, graph_ids} =
      OptionParser.parse!(args, strict: [authority: :string, note: :string, list: :boolean])

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:crypto)
    {:ok, _} = Application.ensure_all_started(:jason)

    unless Ledger.enabled?() do
      Mix.raise("the ledger is disabled in this environment; a retirement would not persist")
    end

    cond do
      opts[:list] -> list_retirements()
      graph_ids == [] -> Mix.raise("no graph id given (or pass --list)")
      true -> retire_all(graph_ids, opts)
    end
  end

  defp list_retirements do
    case Ledger.graph_retirements() do
      {:ok, []} ->
        Mix.shell().info("no graph retirements recorded")

      {:ok, rows} ->
        Enum.each(rows, fn row ->
          Mix.shell().info(
            "#{row["graph_id"]} - retired_at=#{row["retired_at"]} " <>
              "authority=#{row["authority"]} note=#{row["note"]}"
          )
        end)

      {:error, reason} ->
        Mix.raise("cannot read retirements: #{inspect(reason)}")
    end
  end

  defp retire_all(graph_ids, opts) do
    authority =
      opts[:authority] ||
        Mix.raise("--authority is required (the ruling that ordered the retirement)")

    note = opts[:note] || ""

    Enum.reduce_while(graph_ids, [], fn graph_id, retired ->
      case Ledger.retire_graph(graph_id, authority, note) do
        {:ok, row} ->
          Mix.shell().info(
            "retired #{row["graph_id"]} at #{row["retired_at"]} - authority: #{row["authority"]}"
          )

          {:cont, retired ++ [graph_id]}

        {:error, reason} ->
          done =
            case retired do
              [] ->
                "nothing was retired"

              _ ->
                "already retired in this run: #{Enum.join(retired, ", ")} " <>
                  "(journaled; re-running is idempotent)"
            end

          Mix.raise("retiring #{graph_id} failed: #{inspect(reason)} -- #{done}")
      end
    end)
  end
end
