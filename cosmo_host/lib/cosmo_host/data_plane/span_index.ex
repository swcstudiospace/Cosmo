defmodule CosmoHost.DataPlane.SpanIndex do
  @moduledoc """
  GPC Data-Plane Upgrade, Wave 1 (BUILD-PLAN §3.1/§3.7): the writer
  for the telemetry span index (`continuum_telemetry_span_index`,
  DDL in `CosmoHost.DataPlane.Schema`).

  One row per span the OTel bridge emits, carrying the same
  invocation id as the span and its `continuum_receipts` row, with
  the trace/span ids derived exactly as
  `CosmoHost.Telemetry.OtelBridge` derives them (SHA-256 of the
  invocation id), so ledger, index and collector export all join on
  the same ids.

  Evidence-path discipline (§3.1): the receipt write in
  `CosmoHost.Telemetry.record/4` is the evidence append — synchronous,
  first. This index write is telemetry class at the write gate: it
  queues behind evidence and checkpoints and is shed first under
  load. A shed or failed index write degrades the host to
  receipt-only telemetry for that invocation; it never fails or
  stalls the invocation itself.
  """

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.DataPlane.WriteGate
  alias CosmoHost.Telemetry.OtelBridge

  @doc "Trace and span ids for an invocation id, derived as the OTel bridge derives them."
  def ids(invocation_id) do
    digest = :crypto.hash(:sha256, to_string(invocation_id))

    %{
      trace_id: digest |> binary_part(0, 16) |> Base.encode16(case: :lower),
      span_id: digest |> binary_part(16, 8) |> Base.encode16(case: :lower)
    }
  end

  @doc """
  Build the span-index row for one invocation. `detail` is used only
  for the `elapsed_ms=N` duration convention the bridge already
  honours; the detail text itself is never indexed (the receipt in
  `continuum_receipts` is the record of record).
  """
  def row(invocation_id, tool, outcome, detail, correlation) do
    %{trace_id: trace_id, span_id: span_id} = ids(invocation_id)
    now = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    duration = elapsed_ms(detail)

    # The span covers the invocation, not its indexing instant: the
    # start is the end minus the recorded duration, exactly as the
    # OTel bridge computes its span start (review F-3).
    started = if duration, do: DateTime.add(now, -duration, :millisecond), else: now

    %{
      "invocation_id" => to_string(invocation_id),
      "receipt_id" => to_string(invocation_id),
      "trace_id" => trace_id,
      "span_id" => span_id,
      "tool" => to_string(tool),
      "outcome" => to_string(outcome),
      "correlation_id" => to_string(correlation),
      "span_shape_version" => OtelBridge.span_shape_version(),
      "started_at" => DateTime.to_iso8601(started),
      "duration_ms" => duration,
      "recorded_at" => DateTime.to_iso8601(now)
    }
  end

  @doc "Insert one span-index row directly (the write the gate queues). Returns :ok or {:error, reason}."
  def record_span(invocation_id, tool, outcome, detail, correlation) do
    r = row(invocation_id, tool, outcome, detail, correlation)

    values = [
      r["invocation_id"],
      r["receipt_id"],
      r["trace_id"],
      r["span_id"],
      r["tool"],
      r["outcome"],
      r["correlation_id"],
      r["span_shape_version"],
      r["started_at"],
      r["duration_ms"],
      r["recorded_at"]
    ]

    literals =
      Enum.map(values, fn
        nil -> "NULL"
        v when is_integer(v) -> Integer.to_string(v)
        v -> "'" <> Ledger.esc(to_string(v)) <> "'"
      end)

    Ledger.exec(
      "INSERT INTO continuum_telemetry_span_index " <>
        "(invocation_id, receipt_id, trace_id, span_id, tool, outcome, correlation_id, span_shape_version, started_at, duration_ms, recorded_at) " <>
        "VALUES (#{Enum.join(literals, ", ")})"
    )
  end

  @doc """
  Queue one span-index write at the write gate (telemetry class —
  behind evidence and checkpoints, shed first). When the gate is not
  running, the write runs directly; the caller of record
  (`CosmoHost.Telemetry`) dispatches this from a supervised task, so
  either path stays off the evidence path.
  """
  def index_later(invocation_id, tool, outcome, detail, correlation) do
    WriteGate.submit(:telemetry, fn ->
      record_span(invocation_id, tool, outcome, detail, correlation)
    end)
  end

  defp elapsed_ms(detail) do
    case Regex.run(~r/elapsed_ms=(\d+)/, to_string(detail)) do
      [_, ms] -> String.to_integer(ms)
      _ -> nil
    end
  end
end
