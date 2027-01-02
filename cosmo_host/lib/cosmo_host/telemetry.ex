defmodule CosmoHost.Telemetry do
  @moduledoc """
  Invocation telemetry (keep-list K13 — the obligation the Wave 1
  census created).

  The Python build could not prove a single skill invocation or
  slash-command execution from its own records: there was no
  invocation telemetry to search. This host never repeats that
  defect: **every harness operation and every kept-tool invocation
  writes a receipt-shaped record to the continuum ledger**
  (`continuum_receipts`, caller `omega-host`, receipt id prefixed
  `tele-`), so usage is provable from the ledger itself — the same
  store the reconciler already proves.

  A telemetry record is an audit row, not a state transition: writing
  one never changes a node's state, and a failed write is returned to
  the caller, never swallowed silently in production paths (callers
  that must not fail on telemetry — refusal recording in test env —
  say so explicitly).
  """

  alias CosmoHost.Continuum.Ledger

  require Logger

  @doc """
  Write one telemetry record. `tool` is the invoked operation/tool
  name (e.g. `"continuum.land"`, `"qua_gates_run"`), `outcome` its
  result class, `detail` a compact human summary, `correlation` the
  graph / node / pool the invocation belongs to.

  Returns `{:ok, receipt_id}` or `{:error, reason}`.
  """
  def record(tool, outcome, detail, correlation \\ "") do
    id =
      "tele-" <>
        Integer.to_string(:os.system_time(:millisecond)) <>
        "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

    case Ledger.seed_receipt(id, tool, to_string(outcome), to_string(detail), correlation) do
      :ok ->
        emit_span(id, tool, outcome, detail, correlation)
        {:ok, id}

      {:error, _} = error ->
        error
    end
  end

  # GPC Wave 0 telemetry seed (plan 3.7): every successful receipt also
  # emits an OpenTelemetry span through the bridge, carrying this
  # record id as the span invocation id. The bridge is failure-isolated
  # by contract, and this call is wrapped as well: a bridge or
  # collector failure is logged and dropped here, so telemetry
  # degrades to receipt-only and a tool call or transition never
  # fails on span export.
  defp emit_span(id, tool, outcome, detail, correlation) do
    CosmoHost.Telemetry.OtelBridge.emit(id, tool, outcome, detail, correlation)
    :ok
  rescue
    error ->
      Logger.warning("otel span dropped for #{id}: #{inspect(error)}")
      :ok
  catch
    kind, reason ->
      Logger.warning("otel span dropped for #{id}: #{inspect({kind, reason})}")
      :ok
  end

  @doc """
  `record/4` from a task, for a process that must not wait for the ledger.
  When no task can be started (a shutdown) the record is dropped and logged.
  """
  def record_later(tool, outcome, detail, correlation) do
    case Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
           record(tool, outcome, detail, correlation)
         end) do
      {:ok, _pid} -> :ok
      {:error, reason} -> dropped(tool, reason)
    end
  catch
    :exit, reason -> dropped(tool, reason)
  end

  defp dropped(tool, reason) do
    Logger.warning("#{tool} receipt dropped: #{inspect(reason)}")
  end

  @doc "The most recent telemetry records (newest first), read back from the ledger."
  def recent(limit \\ 50) do
    case Ledger.recent_receipts(max(limit * 4, 50)) do
      {:ok, rows} ->
        {:ok,
         rows
         |> Enum.filter(&String.starts_with?(&1["receipt_id"], "tele-"))
         |> Enum.take(limit)}

      {:error, _} = error ->
        error
    end
  end

  @doc "How many telemetry records the ledger holds for one tool name."
  def count_for(tool) do
    case Ledger.query(
           "SELECT count() FROM continuum_receipts WHERE tool = '#{Ledger.esc(tool)}' AND receipt_id LIKE 'tele-%'"
         ) do
      {:ok, [[n] | _]} -> {:ok, if(is_binary(n), do: String.to_integer(n), else: n)}
      {:ok, []} -> {:ok, 0}
      {:error, _} = error -> error
    end
  end
end
