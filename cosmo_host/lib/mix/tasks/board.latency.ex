defmodule Mix.Tasks.Board.Latency do
  @shortdoc "Measure the board ledger's write latency"

  @moduledoc """
  Time single-entry writes through `CosmoHost.Board.Ledger`:

      mix board.latency [N]

  Appends N (default 50) synthetic entries one at a time, prints the
  p50, p95 and max in milliseconds, then deletes them, also when a
  write fails. The rows use ids from 9000000000000000001 up and task id
  0, so no real task or chain is touched; rows left by a killed run are
  removed by the next mirror import. Runs only while the Space is
  canonical: with the host canonical, real writes would take ids above the
  synthetic ones and be deleted with them. Requires the ledger to be
  enabled; the application is not started.
  """

  use Mix.Task

  alias CosmoHost.Board.Ledger

  @default_count 50
  @id_base 9_000_000_000_000_000

  @impl Mix.Task
  def run(args) do
    count = parse_count(args)

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:crypto)
    {:ok, _} = Application.ensure_all_started(:jason)

    # The next real write takes max(id) + 1, inside the synthetic range.
    unless CosmoHost.Board.canonical() == :space do
      Mix.raise("the host board is canonical; synthetic ids would capture real writes")
    end

    unless Ledger.enabled?() do
      Mix.raise("the ledger is disabled in this environment; there is no write to measure")
    end

    with {:error, reason} <- Ledger.ensure_tables() do
      Mix.raise("could not create the board tables: #{inspect(reason)}")
    end

    ids = Enum.map(1..count, &(@id_base + &1))

    try do
      times = ids |> Enum.map(&timed_append/1) |> Enum.sort()

      Mix.shell().info(
        "#{count} appends: p50 #{ms(percentile(times, count, 50))} ms, " <>
          "p95 #{ms(percentile(times, count, 95))} ms, max #{ms(List.last(times))} ms"
      )
    after
      # Every id, not only the acknowledged ones: a write that errored may
      # still have landed.
      with {:error, reason} <- Ledger.delete(:entries, ids) do
        Mix.shell().error(
          "could not delete the synthetic entries (ids #{hd(ids)}..#{List.last(ids)}): " <>
            "#{inspect(reason)}; the next mirror import removes them"
        )
      end
    end
  end

  defp parse_count([]), do: @default_count

  defp parse_count([arg]) do
    case Integer.parse(arg) do
      {count, ""} when count > 0 -> count
      _ -> usage()
    end
  end

  defp parse_count(_args), do: usage()

  @spec usage() :: no_return()
  defp usage, do: Mix.raise("usage: mix board.latency [N], N a positive integer")

  # Microseconds taken by one append.
  defp timed_append(id) do
    row = entry(id)
    started = System.monotonic_time(:microsecond)

    case Ledger.put(:entries, [row]) do
      :ok -> System.monotonic_time(:microsecond) - started
      {:error, reason} -> Mix.raise("append of entry #{id} failed: #{inspect(reason)}")
    end
  end

  defp entry(id) do
    %{
      id: id,
      task_id: 0,
      kind: "update",
      author: "agent",
      body: "board.latency synthetic entry",
      tool_name: nil,
      tool_status: nil,
      call_summary: nil,
      seat: nil,
      session_id: nil,
      model: nil,
      started_at: nil,
      completed_at: nil,
      duration_ms: nil,
      heartbeat_at: nil,
      prev_hash: nil,
      entry_hash: nil,
      created_at: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
    }
  end

  # Nearest rank: the smallest time at or above `p` percent of the samples.
  defp percentile(sorted, count, p), do: Enum.at(sorted, div(count * p + 99, 100) - 1)

  defp ms(microseconds), do: :erlang.float_to_binary(microseconds / 1000, decimals: 1)
end
