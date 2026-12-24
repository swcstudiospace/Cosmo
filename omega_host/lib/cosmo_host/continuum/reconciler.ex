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
  (taxonomy rule 2). Runs on a supervised schedule and on demand.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Flow, Ledger, Machine, Node}

  # ------------------------------------------------------------------
  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Reconcile every node under `prefix` now; returns the report."
  def reconcile_now(prefix \\ "") do
    GenServer.call(__MODULE__, {:reconcile, prefix}, 120_000)
  end

  @doc "The most recent reconciliation report, or nil."
  def last_report, do: GenServer.call(__MODULE__, :last_report)

  # ------------------------------------------------------------------
  # Server

  defp cfg, do: Application.get_env(:omega_host, __MODULE__, [])

  @impl true
  def init(_opts) do
    state = %{last: nil, interval: Keyword.get(cfg(), :interval_ms, 300_000)}

    if Keyword.get(cfg(), :enabled, true) do
      Process.send_after(self(), :tick, state.interval)
      {:ok, state}
    else
      {:ok, %{state | interval: nil}}
    end
  end

  @impl true
  def handle_info(:tick, state) do
    report = do_reconcile("")
    Process.send_after(self(), :tick, state.interval)
    {:noreply, %{state | last: report}}
  end

  @impl true
  def handle_call({:reconcile, prefix}, _from, state) do
    report = do_reconcile(prefix)
    {:reply, report, %{state | last: report}}
  end

  def handle_call(:last_report, _from, state) do
    {:reply, state.last, state}
  end

  # ------------------------------------------------------------------
  # The reconciliation itself

  def do_reconcile(prefix) do
    {:ok, node_ids} = Ledger.nodes_under_prefix(prefix)
    results = Enum.map(node_ids, &check_node/1)

    totals = %{
      "nodes" => length(results),
      "nodes_ok" => Enum.count(results, & &1["ok"]),
      "machine_history_total" => sum(results, "machine_history"),
      "ledger_rows_total" => sum(results, "ledger_rows"),
      "flow_events_total" => sum(results, "flow_events"),
      "by_state" =>
        Enum.reduce(results, %{}, fn r, acc ->
          Map.update(acc, r["state"], 1, &(&1 + 1))
        end)
    }

    held_graphs =
      results
      |> Enum.reject(& &1["ok"])
      |> Enum.map(&Continuum.graph_of(&1["node_id"]))
      |> Enum.uniq()

    report = %{
      "kernel" => "@continuum/kernel " <> Continuum.kernel_version(),
      "host" => "omega-host (OTP)",
      "scope" => prefix <> "* nodes",
      "at" => Continuum.iso_now(),
      "totals" => totals,
      "nodes_detail" => results,
      "held_graphs" => held_graphs,
      "all_ok" => held_graphs == []
    }

    publish_report(report, prefix)
    report
  end

  defp check_node(node_id) do
    {:ok, rows} = Ledger.transitions(node_id)
    ledger = Enum.map(rows, &[&1["from"], &1["to"], &1["event"]])

    {machine, machine_state, snapshot_ok} =
      case Ledger.fetch_snapshot_row(node_id) do
        {:ok, {state, snapshot}} ->
          history =
            Enum.map(snapshot["context"]["history"] || [], &[&1["from"], &1["to"], &1["event"]])

          {history, state, true}

        _ ->
          {[], "", false}
      end

    flow =
      case Flow.subject_count("continuum.machine." <> node_id) do
        {:ok, count} -> count
        {:error, _} -> -1
      end

    process_match =
      case Node.whereis(node_id) do
        pid when is_pid(pid) ->
          live = Node.machine(node_id)
          Enum.map(Machine.history(live), &[&1["from"], &1["to"], &1["event"]]) == machine

        nil ->
          nil
      end

    sequence_match = ledger == machine
    counts_match = length(ledger) == length(machine) and length(ledger) == flow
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

  defp sum(results, key), do: results |> Enum.map(& &1[key]) |> Enum.sum()

  # Report the run: file + receipt + flow announcement + log. A
  # divergent graph is named held, with the per-node evidence in the
  # report file and the receipt detail — never silently (moduledoc).
  defp publish_report(report, _prefix) do
    dir = Path.join(System.tmp_dir!(), "omega_host_reconciliations")
    File.mkdir_p!(dir)
    stamp = DateTime.utc_now() |> DateTime.to_unix(:millisecond)
    path = Path.join(dir, "reconciliation-#{stamp}.json")
    File.write!(path, Jason.encode!(report, pretty: true))

    totals = report["totals"]

    detail =
      "nodes_ok=#{totals["nodes_ok"]}/#{totals["nodes"]} " <>
        "history=#{totals["machine_history_total"]} ledger=#{totals["ledger_rows_total"]} " <>
        "flow=#{totals["flow_events_total"]} report=#{path}"

    outcome = if report["all_ok"], do: "ok", else: "divergence"

    case Ledger.seed_receipt(
           "rcpt-reconcile-#{stamp}",
           "continuum-reconcile",
           outcome,
           detail,
           report["scope"]
         ) do
      :ok -> :ok
      {:error, reason} -> Logger.warning("reconciler: receipt write failed: #{inspect(reason)}")
    end

    graphs =
      report["nodes_detail"]
      |> Enum.map(&Continuum.graph_of(&1["node_id"]))
      |> Enum.uniq()

    for graph_id <- graphs do
      graph_ok = graph_id not in report["held_graphs"]

      Flow.announce(
        graph_id,
        "reconciliation",
        if(graph_ok, do: "reconciled ok — " <> detail, else: "HELD — divergence: " <> detail)
      )
    end

    if report["all_ok"] do
      Logger.info("reconciler: #{detail} — ALL OK")
    else
      divergent =
        report["nodes_detail"]
        |> Enum.reject(& &1["ok"])
        |> Enum.map_join("; ", fn r ->
          "#{r["node_id"]}: history=#{r["machine_history"]} ledger=#{r["ledger_rows"]} " <>
            "flow=#{r["flow_events"]} seq_match=#{r["sequence_match"]} " <>
            "first_divergence=#{inspect(r["first_divergence"])}"
        end)

      Logger.error(
        "reconciler: DIVERGENCE — graphs held: #{inspect(report["held_graphs"])} — #{divergent}"
      )
    end

    :ok
  end
end
