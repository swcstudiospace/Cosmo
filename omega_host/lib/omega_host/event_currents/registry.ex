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
  alias OmegaHost.Learning.Store

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_current_streams (
        stream_id       VARCHAR NOT NULL UNIQUE,
        subject_pattern VARCHAR,
        schema_ref      VARCHAR,
        retention       VARCHAR,
        graph_id        VARCHAR,
        defined_at      VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_current_checkpoints (
        epoch_node_id VARCHAR NOT NULL UNIQUE,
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
      "schema_ref" => composed_schema_ref(attrs),
      "retention" => attrs["retention"] || "",
      # The graph id is always derived from the stream id — a
      # caller-supplied graph_id is never taken on trust.
      "graph_id" => "event-currents/" <> to_string(stream_id),
      # Carried so the graph is registered under its real owner;
      # undefine_stream/2 requires that owner to match exactly (F-23).
      "owner" => if(is_binary(attrs["owner"]), do: attrs["owner"], else: ""),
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

  # A caller-supplied schema_ref is never taken on trust: with
  # content the digest is computed here, and without content only a
  # well-formed sha256 (64 lowercase hex) over a supplied path is
  # composed. Anything else yields no schema ref.
  defp composed_schema_ref(attrs) do
    cond do
      is_binary(attrs["schema_content"]) ->
        digest =
          :crypto.hash(:sha256, attrs["schema_content"])
          |> Base.encode16(case: :lower)

        "#{attrs["schema_path"]} sha256:#{digest}"

      true ->
        ""
    end
  end

  defp valid_sha256?(value), do: Regex.match?(~r/^[0-9a-f]{64}$/, value)

  @doc "True for a single id segment: non-empty binary with no `/`, whitespace, `.`, or NATS wildcards `*`/`>`."
  def valid_segment?(value) when is_binary(value) do
    value != "" and value not in [".", ".."] and not Regex.match?(~r/[\s\/\.\*\>]/, value)
  end

  def valid_segment?(_value), do: false

  @doc "Insert one stream definition row (append-only; a stream may be defined once)."
  def insert_stream(row) do
    with :ok <- validate_stream_row(row) do
      insert_stream_checked(row)
    end
  end

  defp validate_stream_row(row) do
    derived = "event-currents/" <> to_string(row["stream_id"])

    cond do
      not valid_segment?(row["stream_id"]) ->
        {:error, :invalid_stream_id}

      row["graph_id"] != derived ->
        {:error, :graph_id_mismatch}

      not Enum.all?(~w(subject_pattern schema_ref retention graph_id defined_at), &(is_binary(row[&1]))) ->
        {:error, :invalid_stream_row}

      true ->
        :ok
    end
  end

  defp insert_stream_checked(row) do
    case fetch_stream(row["stream_id"]) do
      {:ok, _existing} ->
        {:error, :stream_already_defined}

      _ ->
        Ledger.exec(
          "INSERT INTO continuum_current_streams (stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at) " <>
            "VALUES (#{lit(row["stream_id"])}, #{lit(row["subject_pattern"])}, #{lit(row["schema_ref"])}, " <>
            "#{lit(row["retention"])}, #{lit(row["graph_id"])}, #{lit(row["defined_at"])})"
        )
    end
  end

  @doc "Insert one proven-checkpoint row (append-only; one per epoch node). Sequences must be non-negative integers, and a bound verifier receipt/outcome must already exist (F-1)."
  def insert_checkpoint(row) do
    with :ok <- validate_checkpoint_row(row),
         {:ok, stream_seq} <- num(row["stream_seq"], :stream_seq),
         {:ok, consumer_seq} <- num(row["consumer_seq"], :consumer_seq),
         :ok <- non_negative(stream_seq, :stream_seq),
         :ok <- non_negative(consumer_seq, :consumer_seq),
         :ok <- checkpoint_absent(row["epoch_node_id"]),
         :ok <- verifier_bound?(row),
         :ok <- consumer_monotonic?(row, consumer_seq) do
      Ledger.exec(
        "INSERT INTO continuum_current_checkpoints (epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id) " <>
          "VALUES (#{lit(row["epoch_node_id"])}, #{lit(row["subscription"])}, #{stream_seq}, " <>
          "#{consumer_seq}, #{lit(row["checkpoint_at"])}, #{lit(row["receipt_id"])})"
      )
    end
  end

  defp validate_checkpoint_row(row) do
    expected_subscription =
      case Regex.run(~r/^event-currents\/[^\s\/]+\/epoch-(.+)-\d+$/, to_string(row["epoch_node_id"])) do
        [_, consumer] -> "sub-" <> consumer
        _ -> nil
      end

    cond do
      is_nil(expected_subscription) -> {:error, :invalid_epoch_node_id}
      row["subscription"] != expected_subscription -> {:error, :subscription_mismatch}
      not (is_binary(row["receipt_id"]) and row["receipt_id"] != "") -> {:error, :invalid_receipt_id}
      true -> :ok
    end
  end

  # F-4: a new proven row must strictly advance its subscription's
  # proven consumer_seq (checked after verifier_bound? so the
  # plane-disabled :unproven_checkpoint posture is unchanged).
  defp consumer_monotonic?(row, consumer_seq_literal) do
    consumer_seq = consumer_seq_literal |> Integer.parse() |> elem(0)

    case latest_checkpoint_for(row["subscription"]) do
      {:ok, previous} ->
        if is_integer(previous["consumer_seq"]) and consumer_seq > previous["consumer_seq"] do
          :ok
        else
          {:error, :checkpoint_not_monotonic}
        end

      :none ->
        :ok

      {:error, _} ->
        {:error, :checkpoint_predecessor_unreadable}
    end
  end

  defp non_negative(literal, field) do
    case Integer.parse(literal) do
      {n, ""} when n >= 0 -> :ok
      _ -> {:error, {:invalid_integer, field}}
    end
  end

  # A proven row may only be written against an existing verifier
  # receipt+outcome bound to this epoch with matching observed
  # sequences (fail closed when the plane is disabled/unreadable).
  defp verifier_bound?(row) do
    epoch = row["epoch_node_id"]
    receipt_id = row["receipt_id"]
    expected_ref = "checkpoint:#{epoch}@consumer_seq=#{row["consumer_seq"]}"

    with {:ok, outcome} <- Store.fetch_outcome(receipt_id),
         true <- outcome["node_id"] == epoch and outcome["episode_id"] == epoch,
         true <- outcome["verdict"] == "pass" and outcome["scorer_kind"] in ["verifier", "gate"],
         true <- expected_ref in (outcome["evidence_refs"] || []),
         {:ok, receipt} <- Ledger.fetch_receipt(receipt_id),
         true <- receipt["tool"] == "event-currents.checkpoint" and receipt["outcome"] == "pass",
         true <- receipt["correlation_id"] == epoch,
         {:ok, detail} <- Jason.decode(receipt["detail"] || ""),
         true <- detail["epoch_node_id"] == epoch,
         true <- to_int(detail["observed_stream_seq"]) == to_int(row["stream_seq"]) and
                   to_int(detail["observed_consumer_seq"]) == to_int(row["consumer_seq"]),
         true <- is_list(detail["checks"]) and Enum.all?(detail["checks"], &(&1["result"] == "pass")) do
      :ok
    else
      _ -> {:error, :unproven_checkpoint}
    end
  end

  defp checkpoint_absent(epoch_node_id) do
    case fetch_checkpoint(epoch_node_id) do
      {:ok, _existing} -> {:error, :checkpoint_already_recorded}
      _ -> :ok
    end
  end

  # ------------------------------------------------------------------
  # Reads

  @doc "Fetch one stream definition (the latest row if legacy duplicates exist): `{:ok, row} | :none | {:error, _}`."
  def fetch_stream(stream_id) do
    case Ledger.query(
           "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at " <>
             "FROM continuum_current_streams WHERE stream_id = #{lit(stream_id)} ORDER BY defined_at DESC, stream_id DESC"
         ) do
      {:ok, [row | _]} -> {:ok, stream_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Fetch the proven checkpoint for one epoch node (latest row): `{:ok, row} | :none | {:error, _}`."
  def fetch_checkpoint(epoch_node_id) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE epoch_node_id = #{lit(epoch_node_id)} ORDER BY checkpoint_at DESC, epoch_node_id DESC"
         ) do
      {:ok, [row | _]} -> {:ok, checkpoint_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Every registered stream row (the currents catalogue read). `limit` must be a non-negative integer."
  def list_streams(limit \\ 500) do
    case valid_limit(limit) do
      {:ok, limit} ->
        case Ledger.query(
               "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at " <>
                 "FROM continuum_current_streams ORDER BY defined_at ASC, stream_id ASC LIMIT #{limit}"
             ) do
          {:ok, rows} -> {:ok, Enum.map(rows, &stream_from_row/1)}
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Proven checkpoint rows for one subscription in proven order
  (`consumer_seq` ascending — under the monotonicity enforced at
  insert, that is insertion order). With no `limit`, every row is
  returned (paged internally, never silently truncated at 500);
  an explicit `limit` must be a non-negative integer and caps the
  result. Use `latest_checkpoint_for/1` for the latest row.
  """
  def checkpoints_for(subscription, limit \\ nil) do
    case limit do
      nil ->
        checkpoints_pages(subscription, 0, [])

      _ ->
        case valid_limit(limit) do
          {:ok, limit} -> checkpoints_query(subscription, "LIMIT #{limit}")
          {:error, _} = error -> error
        end
    end
  end

  defp checkpoints_query(subscription, limit_clause) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE subscription = #{lit(subscription)} " <>
             "ORDER BY consumer_seq ASC, epoch_node_id ASC #{limit_clause}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &checkpoint_from_row/1)}
      {:error, _} = error -> error
    end
  end

  defp checkpoints_pages(subscription, offset, acc) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE subscription = #{lit(subscription)} " <>
             "ORDER BY consumer_seq ASC, epoch_node_id ASC LIMIT 500 OFFSET #{offset}"
         ) do
      {:ok, rows} when length(rows) == 500 ->
        checkpoints_pages(subscription, offset + 500, acc ++ Enum.map(rows, &checkpoint_from_row/1))

      {:ok, rows} ->
        {:ok, acc ++ Enum.map(rows, &checkpoint_from_row/1)}

      {:error, _} = error ->
        error
    end
  end

  @doc "The proven predecessor for a subscription: highest consumer_seq (not caller checkpoint_at, not first-500 tail)."
  def latest_checkpoint_for(subscription) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE subscription = #{lit(subscription)} ORDER BY consumer_seq DESC, epoch_node_id DESC LIMIT 1"
         ) do
      {:ok, [row | _]} -> {:ok, checkpoint_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc """
  The proven predecessor of a candidate `consumer_seq` for a
  subscription, excluding one epoch node (itself, when re-verifying
  an already-seeded checkpoint at LAND time): `:ok, row | :none | {:error, _}`.
  """
  def predecessor_for(subscription, consumer_seq, exclude_epoch_node_id) do
    case num(consumer_seq, :consumer_seq) do
      {:ok, seq} ->
        case Ledger.query(
               "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
                 "FROM continuum_current_checkpoints WHERE subscription = #{lit(subscription)} " <>
                 "AND epoch_node_id != #{lit(exclude_epoch_node_id)} AND consumer_seq < #{seq} " <>
                 "ORDER BY consumer_seq DESC, epoch_node_id DESC LIMIT 1"
             ) do
          {:ok, [row | _]} -> {:ok, checkpoint_from_row(row)}
          {:ok, []} -> :none
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp valid_limit(limit) when is_integer(limit) and limit >= 0, do: {:ok, limit}

  defp valid_limit(limit) when is_binary(limit) do
    case Integer.parse(limit) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> {:error, :invalid_limit}
    end
  end

  defp valid_limit(_limit), do: {:error, :invalid_limit}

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

  # Sequences are interpolated unquoted, so only a validated integer
  # literal may pass: integers as-is, binaries only when they parse
  # wholesale as an integer; anything else is rejected, never verbatim.
  defp num(nil, field), do: {:error, {:invalid_integer, field}}
  defp num(value, _field) when is_integer(value), do: {:ok, Integer.to_string(value)}

  defp num(value, field) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> {:ok, Integer.to_string(n)}
      _ -> {:error, {:invalid_integer, field}}
    end
  end

  defp num(_value, field), do: {:error, {:invalid_integer, field}}

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)

  # NULL/unparseable sequences stay nil (corrupt/absent) — never a
  # fabricated proven 0.
  defp to_int(n) when is_binary(n) do
    case Integer.parse(n) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp to_int(_other), do: nil
end
