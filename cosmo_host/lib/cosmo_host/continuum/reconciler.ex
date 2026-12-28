defmodule CosmoHost.Continuum.Reconciler do
  @moduledoc """
  The reconciler (kernel SPEC §1/§8): for every node under a prefix,
  three records must agree exactly —

    * the **machine history** (from the persisted snapshot),
    * the **ledger rows** (`continuum_transitions`),
    * the **flow events** (JetStream `CONTINUUM_MACHINES`,
      `continuum.machine.<node_id>`)

  — same count, same (from, to, event) sequence, same final state.
  Where a node process is alive on this host, its in-memory history
  must also equal the snapshot's (a fourth leg the reference
  reconciler cannot check from outside the host).

  Divergence is **reported as a held graph, with the evidence, never
  silently**: the run's report is written to a file, ledgered as a
  receipt (`continuum_receipts`, outcome `ok` or `divergence`),
  announced on the flow (`continuum.graph.<graph_id>`, kind
  `reconciliation`), logged, and kept as `last_report/0`. The
  reconciler never rewrites history to force agreement — a divergent
  graph waits in place, held, until its owning lane repairs the record
  (taxonomy rule 2).

  A graph may be **retired** by a recorded owner disposition
  (Ledger.retire_graph/3, journaled in continuum_graph_retirements):
  its divergence stays in the report's per-node evidence, but the graph
  is reported under "retired_graphs", not "held_graphs", and no
  longer holds the run's verdict. Retirement changes a graph's
  disposition, never its history. Runs on a supervised schedule and
  on demand.

  Infrastructure failure is not divergence. A node whose ledger reads
  fail is listed under `"unavailable"` (not held) and the run is not
  `all_ok`; a failed flow count reports `"flow_events" => nil` and
  leaves the verdict to the other legs.

  Each run executes in its own monitored process, one at a time, so
  the server stays responsive. Callers asking for the prefix already
  running (or queued) share that run's report.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Flow, Ledger, Machine, Node}

  @max_reports 100
  @reconcile_timeout 120_000
  @call_timeout 5_000

  @default_io %{
    nodes: &Ledger.nodes_under_prefix/1,
    transitions: &Ledger.transitions/1,
    snapshot: &Ledger.fetch_snapshot_row/1,
    flow_count: &Flow.subject_count/1,
    receipt: &Ledger.seed_receipt/5,
    retired: &Ledger.retired_graph_ids/0,
    announce: &Flow.announce/3
  }

  # ------------------------------------------------------------------
  # Client API

  @doc """
  Start the reconciler. Options: `:name`, `:enabled` and
  `:interval_ms` (default from app config), `:report_dir`, and `:io`
  (replaces ledger/flow functions; test seam).
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Reconcile every node under `prefix` now; returns the report, or
  `{:error, reason}` when the run crashed.
  """
  @spec reconcile_now(String.t(), GenServer.server()) :: map() | {:error, term()}
  def reconcile_now(prefix \\ "", server \\ __MODULE__) do
    GenServer.call(server, {:reconcile, prefix}, @reconcile_timeout)
  end

  @doc "The most recent reconciliation report, or nil."
  @spec last_report(GenServer.server()) :: map() | nil
  def last_report(server \\ __MODULE__),
    do: GenServer.call(server, :last_report, @call_timeout)

  # ------------------------------------------------------------------
  # Server

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  @impl true
  def init(opts) do
    opts = Keyword.merge(cfg(), opts)

    state = %{
      last: nil,
      interval: Keyword.get(opts, :interval_ms, 300_000),
      run: nil,
      pending: [],
      io: Map.merge(@default_io, Keyword.get(opts, :io, %{})),
      report_dir: Keyword.get_lazy(opts, :report_dir, &default_report_dir/0)
    }

    if Keyword.get(opts, :enabled, true), do: Process.send_after(self(), :tick, state.interval)

    {:ok, state}
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, state.interval)
    {:noreply, request(state, "", [])}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{run: %{ref: ref} = run} = state) do
    {last, reply} =
      case reason do
        {:shutdown, {:report, report}} ->
          {report, report}

        _ ->
          Logger.error("reconciler: run for #{inspect(run.prefix)} crashed: #{inspect(reason)}")
          {state.last, {:error, reason}}
      end

    Enum.each(run.waiters, &GenServer.reply(&1, reply))
    {:noreply, start_pending(%{state | last: last, run: nil})}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call({:reconcile, prefix}, from, state) do
    {:noreply, request(state, prefix, [from])}
  end

  def handle_call(:last_report, _from, state) do
    {:reply, state.last, state}
  end

  # ------------------------------------------------------------------
  # Run scheduling

  defp request(%{run: nil} = state, prefix, waiters),
    do: %{state | run: start_run(state, prefix, waiters)}

  defp request(%{run: %{prefix: prefix} = run} = state, prefix, waiters),
    do: %{state | run: %{run | waiters: waiters ++ run.waiters}}

  defp request(state, prefix, waiters) do
    pending =
      case List.keyfind(state.pending, prefix, 0) do
        nil ->
          state.pending ++ [{prefix, waiters}]

        {^prefix, queued} ->
          List.keyreplace(state.pending, prefix, 0, {prefix, waiters ++ queued})
      end

    %{state | pending: pending}
  end

  defp start_pending(%{pending: []} = state), do: state

  defp start_pending(%{pending: [{prefix, waiters} | rest]} = state),
    do: %{state | pending: rest, run: start_run(state, prefix, waiters)}

  defp start_run(%{io: io, report_dir: dir}, prefix, waiters) do
    {_pid, ref} =
      spawn_monitor(fn -> exit({:shutdown, {:report, do_reconcile(prefix, io, dir)}}) end)

    %{ref: ref, prefix: prefix, waiters: waiters}
  end

  # ------------------------------------------------------------------
  # The reconciliation itself

  # The retirement read is an io seam like the rest; a seam map
  # without the key (or with a malformed one) degrades to "no
  # retirements" — fail-closed, never a crash.
  # A seam that raises or exits is an error like any other: the run
  # fails closed (graphs stay held), never crashes.
  defp safe_retired_ids(io) do
    retired_fun(io).()
  rescue
    error -> {:error, {:retired_seam_raised, error}}
  catch
    :exit, reason -> {:error, {:retired_seam_exit, reason}}
  end

  defp retired_fun(io) do
    case Map.get(io, :retired) do
      fun when is_function(fun, 0) -> fun
      _ -> fn -> {:ok, []} end
    end
  end

  defp do_reconcile(prefix, io, dir) do
    {results, listing_error} =
      case io.nodes.(prefix) do
        {:ok, node_ids} -> {Enum.map(node_ids, &check_node(&1, io)), nil}
        {:error, reason} -> {[], "ledger node listing failed: " <> inspect(reason)}
      end

    totals = %{
      "nodes" => length(results),
      "nodes_ok" => Enum.count(results, & &1["ok"]),
      "machine_history_total" => sum(results, "machine_history"),
      "ledger_rows_total" => sum(results, "ledger_rows"),
      "flow_events_total" => sum(results, "flow_events"),
      "flow_unavailable" => Enum.count(results, &(&1["flow_events"] == nil)),
      "by_state" =>
        Enum.reduce(results, %{}, fn r, acc ->
          Map.update(acc, r["state"], 1, &(&1 + 1))
        end)
    }

    {unavailable, checked} = Enum.split_with(results, & &1["unavailable"])

    divergent_graphs =
      checked
      |> Enum.reject(& &1["ok"])
      |> Enum.map(&Continuum.graph_of(&1["node_id"]))
      |> Enum.uniq()

    # A graph with a recorded retirement (an append-only owner
    # disposition in the ledger) is reported as retired, not held:
    # its per-node evidence stands untouched, and the retirement —
    # never a rewrite of history — is what changes the verdict.
    # Retired graphs are reported for the whole run scope, divergent
    # or not; only the divergent ones would otherwise be held.
    # A failed or absent retirement read fails closed: graphs stay
    # held.
    retired_ids =
      case safe_retired_ids(io) do
        {:ok, ids} ->
          ids

        {:error, reason} ->
          Logger.warning("reconciler: retirement read failed: #{inspect(reason)}")
          []
      end

    scope_graphs =
      results
      |> Enum.map(&Continuum.graph_of(&1["node_id"]))
      |> Enum.uniq()

    retired_graphs = Enum.filter(scope_graphs, &(&1 in retired_ids))
    held_graphs = divergent_graphs -- retired_graphs

    report = %{
      "kernel" => "@continuum/kernel " <> Continuum.kernel_version(),
      "host" => "omega-host (OTP)",
      "scope" => prefix <> "* nodes",
      "at" => Continuum.iso_now(),
      "totals" => totals,
      "nodes_detail" => results,
      "held_graphs" => held_graphs,
      "retired_graphs" => retired_graphs,
      "unavailable" => Enum.map(unavailable, & &1["node_id"]),
      "all_ok" => held_graphs == [] and unavailable == [] and listing_error == nil
    }

    report = if listing_error, do: Map.put(report, "error", listing_error), else: report

    publish_report(report, io, dir)
    report
  end

  defp check_node(node_id, io) do
    with {:ok, rows} <- io.transitions.(node_id),
         {:ok, snapshot} <- read_snapshot(node_id, io),
         {:ok, live} <- live_history(node_id) do
      compare(node_id, triples(rows), snapshot, live, flow_count(node_id, io))
    else
      {:error, reason} -> unavailable_node(node_id, reason)
    end
  end

  # A missing or undecodable snapshot is a fault in the record; any
  # other failure means the ledger could not be read.
  defp read_snapshot(node_id, io) do
    case io.snapshot.(node_id) do
      {:ok, {state, %{"context" => context}}} when is_map(context) ->
        history = context["history"] || []

        if is_list(history) and Enum.all?(history, &is_map/1),
          do: {:ok, {triples(history), state, true}},
          else: {:ok, {[], "", false}}

      {:ok, {_state, _malformed}} ->
        {:ok, {[], "", false}}

      missing when missing in [:none, {:error, :undecodable_snapshot}] ->
        {:ok, {[], "", false}}

      {:error, _} = error ->
        error
    end
  end

  defp live_history(node_id) do
    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        with {:ok, machine} <- Node.read(node_id),
             do: {:ok, machine |> Machine.history() |> triples()}

      nil ->
        {:ok, nil}
    end
  catch
    :exit, reason -> {:error, {:node_process, reason}}
  end

  defp flow_count(node_id, io) do
    case io.flow_count.("continuum.machine." <> node_id) do
      {:ok, count} -> count
      {:error, _} -> nil
    end
  catch
    :exit, _ -> nil
  end

  defp triples(records), do: Enum.map(records, &[&1["from"], &1["to"], &1["event"]])

  defp unavailable_node(node_id, reason) do
    %{
      "node_id" => node_id,
      "state" => "unavailable",
      "machine_history" => nil,
      "ledger_rows" => nil,
      "flow_events" => nil,
      "unavailable" => true,
      "error" => inspect(reason),
      "ok" => false
    }
  end

  defp compare(node_id, ledger, {machine, machine_state, snapshot_ok}, live, flow) do
    process_match = if live, do: live == machine
    sequence_match = ledger == machine
    counts_match = length(ledger) == length(machine) and flow in [nil, length(ledger)]
    final_match = ledger == [] or List.last(ledger) |> elem_from() == machine_state

    ok =
      snapshot_ok and sequence_match and counts_match and final_match and
        process_match in [true, nil]

    %{
      "node_id" => node_id,
      "state" => machine_state,
      "machine_history" => length(machine),
      "ledger_rows" => length(ledger),
      "flow_events" => flow,
      "sequence_match" => sequence_match,
      "counts_match" => counts_match,
      "final_state_match" => final_match,
      "process_match" => process_match,
      "first_divergence" => first_divergence(ledger, machine),
      "ok" => ok
    }
  end

  defp elem_from([_from, to, _event]), do: to

  defp first_divergence(ledger, machine) do
    ledger
    |> Enum.zip(machine)
    |> Enum.find_index(fn {l, m} -> l != m end)
    |> case do
      nil ->
        if length(ledger) != length(machine) do
          min(length(ledger), length(machine)) + 1
        end

      index ->
        index + 1
    end
  end

  defp sum(results, key), do: results |> Enum.map(&(&1[key] || 0)) |> Enum.sum()

  # Report the run: file + receipt + flow announcement + log. A
  # divergent graph is named held, with the per-node evidence in the
  # report file and the receipt detail — never silently (moduledoc).
  defp publish_report(report, io, dir) do
    stamp = DateTime.utc_now() |> DateTime.to_unix(:millisecond)
    path = write_report(report, dir, stamp)
    totals = report["totals"]

    detail =
      "nodes_ok=#{totals["nodes_ok"]}/#{totals["nodes"]} " <>
        "history=#{totals["machine_history_total"]} ledger=#{totals["ledger_rows_total"]} " <>
        "flow=#{totals["flow_events_total"]} flow_unavailable=#{totals["flow_unavailable"]} " <>
        "unavailable=#{length(report["unavailable"])} report=#{path || "unwritten"}"

    outcome =
      cond do
        report["all_ok"] -> "ok"
        report["held_graphs"] != [] -> "divergence"
        true -> "unavailable"
      end

    best_effort("receipt write", fn ->
      io.receipt.(
        "rcpt-reconcile-#{stamp}",
        "continuum-reconcile",
        outcome,
        detail,
        report["scope"]
      )
    end)

    graphs =
      report["nodes_detail"]
      |> Enum.map(&Continuum.graph_of(&1["node_id"]))
      |> Enum.uniq()

    unavailable_graphs = MapSet.new(report["unavailable"], &Continuum.graph_of/1)

    for graph_id <- graphs do
      message =
        cond do
          graph_id in report["held_graphs"] ->
            "HELD — divergence: "

          graph_id in report["retired_graphs"] ->
            "RETIRED — divergence on record, disposition by recorded ruling: "

          graph_id in unavailable_graphs ->
            "unavailable — not reconciled: "

          true ->
            "reconciled ok — "
        end

      best_effort("announcement", fn ->
        io.announce.(graph_id, "reconciliation", message <> detail)
      end)
    end

    log_outcome(report, detail)
  end

  defp log_outcome(%{"all_ok" => true}, detail),
    do: Logger.info("reconciler: #{detail} — ALL OK")

  defp log_outcome(%{"held_graphs" => []} = report, detail) do
    Logger.warning(
      "reconciler: UNAVAILABLE — #{detail} " <>
        "nodes=#{inspect(report["unavailable"])} #{report["error"]}"
    )
  end

  defp log_outcome(report, _detail) do
    divergent =
      report["nodes_detail"]
      |> Enum.reject(&(&1["ok"] or &1["unavailable"] == true))
      |> Enum.map_join("; ", fn r ->
        "#{r["node_id"]}: history=#{r["machine_history"]} ledger=#{r["ledger_rows"]} " <>
          "flow=#{r["flow_events"]} seq_match=#{r["sequence_match"]} " <>
          "first_divergence=#{inspect(r["first_divergence"])}"
      end)

    Logger.error(
      "reconciler: DIVERGENCE — graphs held: #{inspect(report["held_graphs"])} — #{divergent}"
    )
  end

  # Receipt and announcement are side records: a failure is logged and
  # the report still reaches its callers.
  defp best_effort(what, fun) do
    case fun.() do
      {:error, reason} -> Logger.warning("reconciler: #{what} failed: #{inspect(reason)}")
      _ -> :ok
    end
  rescue
    error -> Logger.warning("reconciler: #{what} raised: #{Exception.message(error)}")
  catch
    :exit, reason -> Logger.warning("reconciler: #{what} exited: #{inspect(reason)}")
  end

  defp default_report_dir,
    do: Path.join(System.tmp_dir() || "/tmp", "cosmo_host_reconciliations")

  # The path written, or nil (logged) when the disk refused.
  defp write_report(report, dir, stamp) do
    path = Path.join(dir, "reconciliation-#{stamp}.json")

    with :ok <- File.mkdir_p(dir),
         {:ok, json} <- Jason.encode(report, pretty: true),
         :ok <- File.write(path, json) do
      prune_reports(dir)
      path
    else
      {:error, reason} ->
        Logger.warning("reconciler: report write to #{path} failed: #{inspect(reason)}")
        nil
    end
  end

  # Millisecond stamps have a fixed width, so names sort by age.
  defp prune_reports(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(&String.match?(&1, ~r/^reconciliation-\d+\.json$/))
        |> Enum.sort(:desc)
        |> Enum.drop(@max_reports)
        |> Enum.each(fn name ->
          case File.rm(Path.join(dir, name)) do
            :ok -> :ok
            {:error, reason} -> Logger.warning("reconciler: prune #{name}: #{inspect(reason)}")
          end
        end)

      {:error, reason} ->
        Logger.warning("reconciler: report listing failed: #{inspect(reason)}")
    end
  end
end
