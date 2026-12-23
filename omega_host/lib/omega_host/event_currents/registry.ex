defmodule OmegaHost.EventCurrents.Registry do
  @moduledoc """
  The Event Currents Continuum's registry store (W1 design §3): the
  two additive ledger tables the currents add to the kernel's four.

  The kernel schema rule is obeyed (SPEC §9, the Learning Store's
  pattern): **additive only** — new tables, never altered columns on
  `continuum_graphs` / `continuum_transitions` / `continuum_receipts`
  / `continuum_snapshots`. Every DDL statement is
  `CREATE TABLE IF NOT EXISTS`, so `ensure_tables/0` is idempotent.

    * `continuum_current_streams` — one row per stream definition:
      `stream_id, subject_pattern, schema_ref, retention, graph_id,
      defined_at`. The `graph_id` is the stream's continuum graph,
      `event-currents/<stream>`. `schema_ref` is the artefact path
      plus the `sha256:` of its content, composed by `stream_row/1`.
    * `continuum_current_checkpoints` — one row per **proven**
      checkpoint: `epoch_node_id, subscription, stream_seq,
      consumer_seq, checkpoint_at, receipt_id`. Consumer progress
      lives here and in receipts — never in machine state (design
      §2). A checkpoint row is written only for a checkpoint the
      independent verifier proved (see
      `OmegaHost.EventCurrents.Checkpoint`).

  Both tables are **insert-only**: this module exposes no update and
  no delete. The registry is append-only like the ledger it sits
  beside (conformance K2). Timestamps are host-supplied ISO-8601
  strings, the ledger's standing convention.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_current_streams (
        stream_id       VARCHAR NOT NULL,
        subject_pattern VARCHAR,
        schema_ref      VARCHAR,
        retention       VARCHAR,
        graph_id        VARCHAR,
        defined_at      VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_current_checkpoints (
        epoch_node_id VARCHAR NOT NULL,
        subscription  VARCHAR,
        stream_seq    BIGINT,
        consumer_seq  BIGINT,
        checkpoint_at VARCHAR,
        receipt_id    VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The registry's table names, in DDL order."
  def tables, do: ["continuum_current_streams", "continuum_current_checkpoints"]

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
      case Ledger.exec(stmt) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Pure row builders (the shape the inserts write; testable with the
  # plane disabled, per the census §7.3 constraint)

  @doc """
  Build a `continuum_current_streams` row from definition attrs.
  `graph_id` is derived from the stream id when not supplied:
  `event-currents/<stream_id>`. `schema_ref` is composed from the
  artefact path and the sha256 of its content:
  `"<path> sha256:<hex>"` — the body itself stays an artefact, never
  a ledger row.
  """
  def stream_row(attrs) do
    stream_id = attrs["stream_id"]

    %{
      "stream_id" => stream_id,
      "subject_pattern" => attrs["subject_pattern"] || "",
      "schema_ref" =>
        attrs["schema_ref"] ||
          "#{attrs["schema_path"]} sha256:#{attrs["schema_sha256"]}",
      "retention" => attrs["retention"] || "",
      "graph_id" => attrs["graph_id"] || "event-currents/" <> to_string(stream_id),
      "defined_at" => attrs["defined_at"] || Continuum.iso_now()
    }
  end

  @doc """
  Build a `continuum_current_checkpoints` row from a proven
  checkpoint: the epoch it proves, the subscription, the stream and
  consumer sequences the verifier independently read, the checkpoint
  timestamp, and the receipt that carries the verification.
  """
  def checkpoint_row(attrs) do
    %{
      "epoch_node_id" => attrs["epoch_node_id"],
      "subscription" => attrs["subscription"],
      "stream_seq" => attrs["stream_seq"],
      "consumer_seq" => attrs["consumer_seq"],
      "checkpoint_at" => attrs["checkpoint_at"] || Continuum.iso_now(),
      "receipt_id" => attrs["receipt_id"]
    }
  end

  # ------------------------------------------------------------------
  # Writes — insert only. There is deliberately no update/delete in
  # this module: the registry is append-only (K2).

  @doc "Insert one stream definition row (append-only)."
  def insert_stream(row) do
    Ledger.exec(
      "INSERT INTO continuum_current_streams (stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at) " <>
        "VALUES (#{lit(row["stream_id"])}, #{lit(row["subject_pattern"])}, #{lit(row["schema_ref"])}, " <>
        "#{lit(row["retention"])}, #{lit(row["graph_id"])}, #{lit(row["defined_at"])})"
    )
  end

  @doc "Insert one proven-checkpoint row (append-only)."
  def insert_checkpoint(row) do
    Ledger.exec(
      "INSERT INTO continuum_current_checkpoints (epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id) " <>
        "VALUES (#{lit(row["epoch_node_id"])}, #{lit(row["subscription"])}, #{num(row["stream_seq"])}, " <>
        "#{num(row["consumer_seq"])}, #{lit(row["checkpoint_at"])}, #{lit(row["receipt_id"])})"
    )
  end

  # ------------------------------------------------------------------
  # Reads

  @doc "Fetch one stream definition: `{:ok, row} | :none | {:error, _}`."
  def fetch_stream(stream_id) do
    case Ledger.query(
           "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at " <>
             "FROM continuum_current_streams WHERE stream_id = #{lit(stream_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, stream_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Fetch the proven checkpoint for one epoch node: `{:ok, row} | :none | {:error, _}`."
  def fetch_checkpoint(epoch_node_id) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE epoch_node_id = #{lit(epoch_node_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, checkpoint_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Every registered stream row (the currents catalogue read)."
  def list_streams(limit \\ 500) do
    case Ledger.query(
           "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at " <>
             "FROM continuum_current_streams LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &stream_from_row/1)}
      {:error, _} = error -> error
    end
  end

  @doc "Every proven checkpoint row for one subscription, in insertion order."
  def checkpoints_for(subscription, limit \\ 500) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE subscription = #{lit(subscription)} LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &checkpoint_from_row/1)}
      {:error, _} = error -> error
    end
  end

  defp stream_from_row([stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at]) do
    %{
      "stream_id" => stream_id,
      "subject_pattern" => subject_pattern,
      "schema_ref" => schema_ref,
      "retention" => retention,
      "graph_id" => graph_id,
      "defined_at" => defined_at
    }
  end

  defp checkpoint_from_row([epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id]) do
    %{
      "epoch_node_id" => epoch_node_id,
      "subscription" => subscription,
      "stream_seq" => to_int(stream_seq),
      "consumer_seq" => to_int(consumer_seq),
      "checkpoint_at" => checkpoint_at,
      "receipt_id" => receipt_id
    }
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp num(nil), do: "NULL"
  defp num(value) when is_integer(value), do: Integer.to_string(value)
  defp num(value) when is_float(value), do: Integer.to_string(trunc(value))
  defp num(value) when is_binary(value), do: value

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
  defp to_int(nil), do: 0
end
