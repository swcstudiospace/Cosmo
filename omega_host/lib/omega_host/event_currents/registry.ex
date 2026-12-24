defmodule OmegaHost.EventCurrents.Registry do
  @moduledoc """
  The Event Currents Continuum's registry store (W1 design §3): the
  three additive ledger tables the currents add to the kernel's four.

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
    * `continuum_current_seed_caps` — persisted sha256 of the
      per-evidence seed capability (receipt_id, node_id), so seeded
      evidence can be rolled back cross-process only by its holder.

  The evidence tables are **insert-only**: no update or delete is
  exposed for streams/checkpoints. The sole delete is
  `delete_seed_cap/1`, removing a consumed seed capability on
  rollback. The registry is append-only like the ledger it sits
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
        owner           VARCHAR,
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
        receipt_id    VARCHAR,
        UNIQUE (subscription, consumer_seq)
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_current_seed_caps (
        receipt_id VARCHAR NOT NULL PRIMARY KEY,
        node_id    VARCHAR,
        cap_hash   VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The registry's table names, in DDL order."
  def tables, do: ["continuum_current_streams", "continuum_current_checkpoints", "continuum_current_seed_caps"]

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    case Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
           case Ledger.exec(stmt) do
             :ok -> {:cont, :ok}
             {:error, _} = error -> {:halt, error}
           end
         end) do
      :ok ->
        # Additive migration for pre-owner tables; best-effort here,
        # the INSERT in insert_stream_checked/1 fails closed if the
        # column is still absent on a backend without the clause.
        _ = Ledger.exec("ALTER TABLE continuum_current_streams ADD COLUMN IF NOT EXISTS owner VARCHAR")
        :ok

      error ->
        error
    end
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
      "retention" => if(is_binary(attrs["retention"]), do: attrs["retention"], else: ""),
      "graph_id" => "event-currents/" <> to_string(stream_id),
      "owner" => if(is_binary(attrs["owner"]), do: attrs["owner"], else: ""),
      "defined_at" => if(is_binary(attrs["defined_at"]), do: attrs["defined_at"], else: Continuum.iso_now())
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
      # F-32: store the full subscription node id (stream-scoped),
      # never the bare sub-<consumer> shared across streams.
      "subscription" => full_subscription(attrs["epoch_node_id"], attrs["subscription"]),
      "stream_seq" => attrs["stream_seq"],
      "consumer_seq" => attrs["consumer_seq"],
      "checkpoint_at" => attrs["checkpoint_at"] || Continuum.iso_now(),
      "receipt_id" => attrs["receipt_id"],
      # F-65: expected predecessor seq at insert time (not a stored column).
      "window_start" => attrs["window_start"]
    }
  end

  @doc "Constant-time-ish equality for fixed-length hex digests (never `==` on a secret hash)."
  def secure_equal?(a, b) when is_binary(a) and is_binary(b) do
    if byte_size(a) == byte_size(b) do
      a_bytes = :binary.bin_to_list(a)
      b_bytes = :binary.bin_to_list(b)

      Enum.zip(a_bytes, b_bytes)
      |> Enum.reduce(0, fn {x, y}, acc -> Bitwise.bor(acc, Bitwise.bxor(x, y)) end)
      |> Kernel.==(0)
    else
      false
    end
  end

  def secure_equal?(_, _), do: false

  # F-1: there is deliberately no public function to mint a seed cap
  # here — a capability is minted only inside
  # `Checkpoint.seed_evidence/4`, after its trusted-observer checks,
  # so no caller can self-authorize the seed-cap gate.

  @doc "True when a seed cap row exists for this receipt/node (distinguishes no-row from a mismatched cap, F-9)."
  def seed_cap_registered?(receipt_id, node_id) do
    case Ledger.query(
           "SELECT cap_hash FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)}"
         ) do
      {:ok, [[_stored]]} -> true
      _ -> false
    end
  end

  @doc "True when `capability` hashes to the stored seed cap for this receipt/node."
  def seed_cap_valid?(receipt_id, node_id, capability) when is_binary(capability) and capability != "" do
    hash = Base.encode16(:crypto.hash(:sha256, capability), case: :lower)

    case Ledger.query(
           "SELECT cap_hash FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)}"
         ) do
      {:ok, [[stored]]} -> secure_equal?(to_string(stored), hash)
      {:ok, []} -> false
      _ -> false
    end
  end

  def seed_cap_valid?(_r, _n, _c), do: false

  @doc "Delete the persisted seed cap for a receipt, gated on presenting its capability for that node (on successful rollback/consume only). An unconditional delete by receipt_id alone is never exposed."
  def delete_seed_cap(receipt_id, node_id, capability) do
    if seed_cap_valid?(receipt_id, node_id, capability) do
      # F-31: gate the DELETE itself on the cap hash (no TOCTOU window).
      hash = Base.encode16(:crypto.hash(:sha256, capability), case: :lower)

      Ledger.exec(
        "DELETE FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)} AND cap_hash = #{lit(hash)}"
      )
    else
      {:error, :seed_cap_invalid}
    end
  end

  @doc "The full subscription node id for an epoch/subscription pair (F-32); a bare `sub-<consumer>` is scoped to the epoch's stream."
  def full_subscription(epoch_node_id, subscription) when is_binary(subscription) do
    case Regex.run(~r/^event-currents\/([^\s\/]+)\/epoch-(.+)-\d+\z/, to_string(epoch_node_id)) do
      [_, stream, consumer] when is_binary(stream) ->
        if valid_segment?(stream) and valid_consumer_segment?(consumer) do
          bare = "sub-" <> consumer
          if subscription == bare or subscription == "event-currents/#{stream}/#{bare}", do: "event-currents/#{stream}/#{bare}", else: subscription
        else
          subscription
        end

      _ ->
        subscription
    end
  end

  def full_subscription(_epoch_node_id, subscription), do: subscription

  @doc "The bare `sub-<consumer>` leaf of a subscription id (full node id or bare)."
  def bare_subscription(subscription) when is_binary(subscription) do
    case String.split(subscription, "/") do
      ["event-currents", _stream, leaf] -> leaf
      _ -> subscription
    end
  end

  def bare_subscription(subscription), do: subscription

  # ------------------------------------------------------------------
  # Writes — insert only. There is deliberately no update/delete in
  # this module: the registry is append-only (K2).

  # A caller-supplied schema_ref is never taken on trust: with
  # content the digest is computed here, and without content only a
  # well-formed sha256 (64 lowercase hex) over a supplied path is
  # composed. Anything else yields no schema ref.
  defp composed_schema_ref(attrs) do
    cond do
      is_binary(attrs["schema_content"]) and is_binary(attrs["schema_path"]) and attrs["schema_path"] != "" ->
        digest = :crypto.hash(:sha256, attrs["schema_content"]) |> Base.encode16(case: :lower)
        "#{attrs["schema_path"]} sha256:#{digest}"

      # F-3: a caller-supplied digest with no content is unverified —
      # never compose a schema_ref from it.

      true ->
        ""
    end
  end

  defp valid_sha256?(value), do: Regex.match?(~r/^[0-9a-f]{64}$/, value)

  @doc "True for a single id segment: non-empty binary with no `/`, whitespace, `.`, NATS wildcards `*`/`>`, or SQL `LIKE` wildcards `%`/`_` handled by escaping — `%` and `\\` are forbidden outright (F-59/F-60)."
  def valid_segment?(value) when is_binary(value) do
    # F-88: quotes are forbidden outright — segments are interpolated
    # into SQL literals, node ids and evidence refs.
    value != "" and value not in [".", ".."] and not Regex.match?(~r/[\s\/\.\*\>%\\=@'\"]/, value)
  end

  def valid_segment?(_value), do: false

  # F-23: a consumer segment must not itself end in `-<digits>` —
  # epoch leaves are parsed as `epoch-<consumer>-<n>` with a greedy
  # consumer capture, so `epoch-billing-1-200` is ambiguous (consumer
  # "billing-1" epoch 200 vs consumer "billing" with a stray suffix).
  # Rejecting the suffix at every consumer parse site makes the split
  # unique; plain valid_segment?/1 is unchanged for other segments.
  def valid_consumer_segment?(value) when is_binary(value) do
    valid_segment?(value) and not Regex.match?(~r/-\d+\z/, value)
  end

  def valid_consumer_segment?(_value), do: false

  @owner_credentials Application.compile_env(:omega_host, :event_currents_owner_credentials, %{})
  @stream_owners Application.compile_env(:omega_host, :event_currents_stream_owners, %{})

  @doc "Insert one stream definition row (append-only; a stream may be defined once). Live, requires the same owner credential + stream-owner authorization as the facade (F-4): opts[:owner_token] must hash to the configured credential for row[\"owner\"] and the configured stream owner must be that owner."
  def insert_stream(row, opts \\ []) do
    with :ok <- validate_stream_row(row),
         :ok <- stream_owner_authenticated?(row, opts) do
      insert_stream_checked(row)
    end
  end

  # Single owner-auth source for the facade and this module (F-6):
  # both compile_env roots live only here, so they cannot diverge.
  @doc "Live owner authentication against the compile-time credential/stream-owner roots (see insert_stream/2)."
  def owner_authenticated?(row, opts), do: stream_owner_authenticated?(row, opts)

  defp stream_owner_authenticated?(row, opts) do
    if Ledger.enabled?() do
      token = if is_list(opts), do: Keyword.get(opts, :owner_token)
      # F-26: compile-time roots only — runtime Application env is
      # mutable by any co-resident caller and must never mint ownership.
      credentials = @owner_credentials
      stream_owners = @stream_owners
      stored = is_map(credentials) && credentials[row["owner"]]
      authorised = is_map(stream_owners) && stream_owners[row["stream_id"]]

      cond do
        not (is_binary(token) and token != "") -> {:error, :stream_owner_unauthenticated}
        not (is_binary(stored) and Regex.match?(~r/^[0-9a-f]{64}$/, stored)) -> {:error, :stream_owner_unauthenticated}
        authorised != row["owner"] -> {:error, :stream_owner_unauthenticated}
        secure_equal?(Base.encode16(:crypto.hash(:sha256, token), case: :lower), stored) -> :ok
        true -> {:error, :stream_owner_unauthenticated}
      end
    else
      # F-29: never skip auth (or pretend success) when disabled.
      {:error, :ledger_disabled}
    end
  end

  @doc "True for a registrable NATS subject pattern: non-empty tokens, `>` only as the final token, `*` only as a whole token, no wildcard embedded in a literal. `\"\"`/nil mean no pattern and are not registrable patterns (F-11)."
  def valid_subject_pattern?(pattern) when is_binary(pattern) and pattern != "" do
    tokens = String.split(pattern, ".")
    last = length(tokens) - 1

    tokens
    |> Enum.with_index()
    |> Enum.all?(fn {token, idx} ->
      cond do
        token == "" -> false
        token == ">" -> idx == last
        token == "*" -> true
        String.contains?(token, ["*", ">"]) -> false
        true -> true
      end
    end)
  end

  def valid_subject_pattern?(_pattern), do: false

  defp validate_stream_row(row) do
    derived = "event-currents/" <> to_string(row["stream_id"])

    cond do
      not valid_segment?(row["stream_id"]) ->
        {:error, :invalid_stream_id}

      row["graph_id"] != derived ->
        {:error, :graph_id_mismatch}

      not Enum.all?(~w(subject_pattern schema_ref retention graph_id defined_at), &(is_binary(row[&1]))) ->
        {:error, :invalid_stream_row}

      row["subject_pattern"] != "" and not valid_subject_pattern?(row["subject_pattern"]) ->
        {:error, :invalid_subject_pattern}

      row["subject_pattern"] != "" and hd(String.split(row["subject_pattern"], ".")) != row["stream_id"] ->
        {:error, :subject_pattern_stream_mismatch}

      row["schema_ref"] != "" and
          not Regex.match?(~r/^[^\s'\\]+ sha256:[0-9a-f]{64}$/, row["schema_ref"]) ->
        {:error, :invalid_schema_ref}

      # F-95: never rely on Ledger.esc alone — reject quote/backslash/
      # control chars in any field interpolated into SQL literals.
      not Enum.all?(~w(subject_pattern schema_ref retention graph_id defined_at owner), fn f ->
            v = row[f]
            is_binary(v) and not Regex.match?(~r/['\\\x00-\x1f\x7f]/, v)
          end) ->
        {:error, :invalid_stream_row}

      true ->
        :ok
    end
  end

  defp insert_stream_checked(row) do
    case fetch_stream(row["stream_id"]) do
      {:ok, _existing} ->
        {:error, :stream_already_defined}

      :none ->
        Ledger.exec(
          "INSERT INTO continuum_current_streams (stream_id, subject_pattern, schema_ref, retention, graph_id, owner, defined_at) " <>
            "VALUES (#{lit(row["stream_id"])}, #{lit(row["subject_pattern"])}, #{lit(row["schema_ref"])}, " <>
            "#{lit(row["retention"])}, #{lit(row["graph_id"])}, #{lit(row["owner"] || "")}, #{lit(row["defined_at"])})"
        )

      {:error, _} = error ->
        error
    end
  end

  @doc "Insert one proven-checkpoint row (append-only; one per epoch node). Sequences must be non-negative integers, and a bound verifier receipt/outcome must already exist (F-1). Live, the caller must also hold the per-evidence seed capability for this receipt/node (minted by Checkpoint.seed_evidence/4 before its writes) — copyable outcome/receipt rows alone never authorize the insert, so a co-resident caller cannot squat the checkpoint slot between the seeder's receipt and checkpoint writes."
  def insert_checkpoint(row, opts \\ []) do
    row = %{row | "subscription" => full_subscription(row["epoch_node_id"], row["subscription"])}

    with {:ok, stream_seq} <- num(row["stream_seq"], :stream_seq),
         {:ok, consumer_seq} <- num(row["consumer_seq"], :consumer_seq),
         :ok <- non_negative(stream_seq, :stream_seq),
         :ok <- non_negative(consumer_seq, :consumer_seq),
         :ok <- seed_cap_authorized?(row, opts),
         :ok <- validate_checkpoint_row(row),
         :ok <- checkpoint_absent(row["epoch_node_id"]),
         :ok <- verifier_bound?(row) do
      atomic_insert_checkpoint(row, stream_seq, consumer_seq)
    end
  end

  # F-36: check-and-insert in ONE statement — the INSERT executes
  # only when no proven row for this (stream-scoped) subscription
  # already has consumer_seq >= candidate, so concurrent seeders
  # cannot both pass against the same predecessor. The
  # UNIQUE(subscription, consumer_seq) constraint is the backstop.
  defp atomic_insert_checkpoint(row, stream_seq, consumer_seq) do
    # F-43: fail closed when the epoch carries no stream to scope by.
    if is_nil(stream_hint(row["epoch_node_id"]) || stream_hint(row["subscription"])) do
      {:error, :invalid_epoch_node_id}
    else
      do_atomic_insert_checkpoint(row, stream_seq, consumer_seq)
    end
  end

  defp do_atomic_insert_checkpoint(row, stream_seq, consumer_seq) do
    scope = scoped_subscription_sql(row["subscription"], row["epoch_node_id"])

    # F-65: when window_start is known, the predecessor at insert time
    # must be exactly it (no intermediate seq slipped in), not merely < candidate.
    window_guard =
      case row["window_start"] do
        ws when is_integer(ws) and ws >= 0 ->
          # F-103: whole window guard is one parenthesized AND group
          # (the ws==0 OR binds only inside the predecessor EXISTS).
          " AND (NOT EXISTS (SELECT 1 FROM continuum_current_checkpoints WHERE #{scope} AND consumer_seq < #{consumer_seq} AND consumer_seq > #{ws})" <>
            " AND (EXISTS (SELECT 1 FROM continuum_current_checkpoints WHERE #{scope} AND consumer_seq = #{ws}" <>
            " AND EXISTS (SELECT 1 FROM continuum_transitions t72 WHERE t72.node_id = continuum_current_checkpoints.epoch_node_id AND t72.event = 'LAND')" <>
            " AND EXISTS (SELECT 1 FROM continuum_outcomes o72 WHERE o72.outcome_id = continuum_current_checkpoints.receipt_id AND o72.node_id = continuum_current_checkpoints.epoch_node_id AND o72.episode_id = continuum_current_checkpoints.epoch_node_id AND o72.verdict = 'pass' AND o72.scorer_kind IN ('verifier', 'gate'))" <>
            " AND EXISTS (SELECT 1 FROM continuum_receipts r72 WHERE r72.receipt_id = continuum_current_checkpoints.receipt_id AND r72.tool = 'event-currents.checkpoint' AND r72.outcome = 'pass' AND r72.correlation_id = continuum_current_checkpoints.epoch_node_id))" <>
            if(ws == 0, do: " OR NOT EXISTS (SELECT 1 FROM continuum_current_checkpoints WHERE #{scope})", else: "") <> "))"

        _ ->
          # F-3: no/invalid window_start fails closed — the guarded
          # INSERT selects zero rows instead of skipping monotonicity.
          " AND 1 = 0"
      end

    sql =
      "INSERT INTO continuum_current_checkpoints (epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id) " <>
        "SELECT #{lit(row["epoch_node_id"])}, #{lit(row["subscription"])}, #{stream_seq}, #{consumer_seq}, " <>
        "#{lit(row["checkpoint_at"])}, #{lit(row["receipt_id"])} " <>
        "WHERE NOT EXISTS (SELECT 1 FROM continuum_current_checkpoints WHERE #{scope} AND consumer_seq >= #{consumer_seq})" <> window_guard

    case Ledger.exec(sql) do
      :ok ->
        case fetch_checkpoint(row["epoch_node_id"]) do
          # F-88: a guarded INSERT that lost a race inserts zero rows
          # yet execs :ok and fetches the winner's row — only return
          # :ok when the fetched row is exactly this candidate.
          {:ok, inserted} ->
            if inserted["epoch_node_id"] == row["epoch_node_id"] and
                 inserted["subscription"] == row["subscription"] and
                 inserted["stream_seq"] == to_int(stream_seq) and
                 inserted["consumer_seq"] == to_int(consumer_seq) and
                 inserted["checkpoint_at"] == row["checkpoint_at"] and
                 inserted["receipt_id"] == row["receipt_id"] do
              :ok
            else
              {:error, :checkpoint_not_monotonic}
            end

          _ ->
            {:error, :checkpoint_not_monotonic}
        end

      {:error, _} = error ->
        error
    end
  end

  defp validate_checkpoint_row(row) do
    expected =
      case Regex.run(~r/^event-currents\/([^\s\/]+)\/epoch-(.+)-\d+\z/, to_string(row["epoch_node_id"])) do
        [_, stream, consumer] when true ->
          if valid_segment?(stream) and valid_consumer_segment?(consumer),
            do: {"sub-" <> consumer, "event-currents/#{stream}/sub-#{consumer}"},
            else: nil

        _ ->
          nil
      end

    cond do
      is_nil(expected) -> {:error, :invalid_epoch_node_id}
      row["subscription"] not in Tuple.to_list(expected) -> {:error, :subscription_mismatch}
      # F-95: receipt/checkpoint_at are lit()-interpolated — reject
      # quote/backslash/control chars outright, not esc()-only.
      not (is_binary(row["receipt_id"]) and row["receipt_id"] != "" and not Regex.match?(~r/['\\\s\x00-\x1f\x7f]/, row["receipt_id"])) -> {:error, :invalid_receipt_id}
      not (is_nil(row["checkpoint_at"]) or (is_binary(row["checkpoint_at"]) and not Regex.match?(~r/['\\\x00-\x1f\x7f]/, row["checkpoint_at"]))) -> {:error, :invalid_checkpoint_at}
      true -> :ok
    end
  end

  defp non_negative(literal, field) do
    case Integer.parse(literal) do
      {n, ""} when n >= 0 -> :ok
      _ -> {:error, {:invalid_integer, field}}
    end
  end

  # F-30: window_start is proven by persisted rows, not the
  # caller's row/detail: genesis => 0, else predecessor's seq.
  defp expected_window_start(row) do
    case predecessor_for(row["subscription"], to_int(row["consumer_seq"]), row["epoch_node_id"]) do
      # F-61: an unlanded/unproven predecessor never anchors a successor
      # via direct insert_checkpoint either — same gate as seed_previous.
      {:ok, pred} ->
        if is_integer(pred["consumer_seq"]) and pred["consumer_seq"] >= 0 and
             (not Ledger.enabled?() or proven_predecessor?(pred)),
           do: pred["consumer_seq"],
           else: :unreadable

      :none -> 0
      _ -> :unreadable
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
         true <- is_integer(detail["window_start"]) and detail["window_start"] >= 0 and
                   (is_nil(row["window_start"]) or row["window_start"] == detail["window_start"]) and
                   expected_window_start(row) == detail["window_start"],
         # F-66: detail seqs must be integers, never float-truncated.
         true <- is_integer(detail["observed_stream_seq"]) and is_integer(detail["observed_consumer_seq"]) and
                   detail["observed_stream_seq"] == to_int(row["stream_seq"]) and
                   detail["observed_consumer_seq"] == to_int(row["consumer_seq"]),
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
           "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, owner, defined_at " <>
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
               "SELECT stream_id, subject_pattern, schema_ref, retention, graph_id, owner, defined_at " <>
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
    # F-59: a bare sub-<consumer> can never be stream-scoped live — surface
    # it instead of silently returning no rows.
    if Ledger.enabled?() and is_nil(stream_hint(subscription)) do
      {:error, :subscription_scope_required}
    else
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
  end

  defp checkpoints_query(subscription, limit_clause) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE #{scoped_subscription_sql(subscription, nil)} " <>
             "ORDER BY consumer_seq ASC, epoch_node_id ASC #{limit_clause}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &checkpoint_from_row/1)}
      {:error, _} = error -> error
    end
  end

  defp checkpoints_pages(subscription, offset, acc) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE #{scoped_subscription_sql(subscription, nil)} " <>
             "ORDER BY consumer_seq ASC, epoch_node_id ASC LIMIT 500 OFFSET #{offset}"
         ) do
      {:ok, rows} when length(rows) == 500 ->
        # F-43: prepend reversed page (O(page)) instead of acc ++ page (O(n^2)).
        checkpoints_pages(subscription, offset + 500, Enum.reverse(Enum.map(rows, &checkpoint_from_row/1)) ++ acc)

      {:ok, rows} ->
        {:ok, Enum.reverse(acc) ++ Enum.map(rows, &checkpoint_from_row/1)}

      {:error, _} = error ->
        error
    end
  end

  @doc "The proven predecessor for a subscription: highest consumer_seq (not caller checkpoint_at, not first-500 tail)."
  def latest_checkpoint_for(subscription) do
    # F-82: a bare sub-<consumer> carries no stream scope live — surface
    # it (as checkpoints_for/2 does) instead of silently returning :none.
    if Ledger.enabled?() and is_nil(stream_hint(subscription)) do
      {:error, :subscription_scope_required}
    else
    # F-71: a malformed-epoch row in scope is corrupt evidence, never
    # silently invisible (which would downgrade it to genesis :none).
    if scoped_corrupt?(subscription, nil),
      do: {:error, :predecessor_unreadable},
      else: do_latest_checkpoint_for(subscription)
    end
  end

  defp do_latest_checkpoint_for(subscription) do
    case Ledger.query(
           "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
             "FROM continuum_current_checkpoints WHERE #{scoped_subscription_sql(subscription, nil)} ORDER BY consumer_seq DESC, epoch_node_id DESC LIMIT 1"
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
    # F-101: an invalid/absent scope is unreadable, never genesis :none
    # (scoped_subscription_sql matching nothing must not downgrade).
    hint_invalid? = is_binary(exclude_epoch_node_id) and exclude_epoch_node_id != "" and is_nil(stream_hint(exclude_epoch_node_id))
    scope_missing? = is_nil(stream_hint(exclude_epoch_node_id)) and is_nil(stream_hint(subscription))

    cond do
      hint_invalid? or scope_missing? -> {:error, :predecessor_unreadable}
      scoped_corrupt?(subscription, exclude_epoch_node_id) -> {:error, :predecessor_unreadable}
      true -> do_predecessor_for(subscription, consumer_seq, exclude_epoch_node_id)
    end
  end

  defp do_predecessor_for(subscription, consumer_seq, exclude_epoch_node_id) do
    case num(consumer_seq, :consumer_seq) do
      {:ok, seq} ->
        case Ledger.query(
               "SELECT epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id " <>
                 "FROM continuum_current_checkpoints WHERE #{scoped_subscription_sql(subscription, exclude_epoch_node_id)} " <>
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

  # F-32: a subscription scope matches its stored forms (full node
  # id and legacy bare leaf) AND, when a stream is derivable, only
  # epochs of that stream — same-named consumers on other streams
  # never share a predecessor sequence.
  # F-71: true when a row whose subscription matches the requested
  # forms carries a malformed epoch_node_id (no derivable stream) —
  # such rows never match the substr prefix scope and must surface
  # as unreadable, not disappear into a genesis :none.
  defp scoped_corrupt?(subscription, epoch_hint) do
    bare = bare_subscription(subscription)
    stream = stream_hint(epoch_hint) || stream_hint(subscription)

    forms =
      Enum.uniq(
        [subscription, bare] ++
          if(is_binary(stream) and valid_segment?(stream) and is_binary(bare),
            do: ["event-currents/#{stream}/#{bare}"],
            else: [])
      )

    sub_sql = "(" <> Enum.map_join(forms, " OR ", &"subscription = #{lit(&1)}") <> ")"

    # F-101: no LIMIT — corruption beyond 500 rows must still surface.
    case Ledger.query("SELECT epoch_node_id FROM continuum_current_checkpoints WHERE #{sub_sql}") do
      {:ok, rows} -> Enum.any?(rows, fn [epoch] -> is_nil(stream_hint(to_string(epoch))) end)
      _ -> false
    end
  end

  defp seed_cap_authorized?(row, opts) do
    if Ledger.enabled?() do
      capability = is_list(opts) && Keyword.get(opts, :seed_capability)

      if seed_cap_valid?(row["receipt_id"], row["epoch_node_id"], capability) do
        :ok
      else
        {:error, :seed_capability_required}
      end
    else
      :ok
    end
  end

  defp scoped_subscription_sql(subscription, epoch_hint) do
    bare = bare_subscription(subscription)
    # F-43: epoch hint stream is mandatory/authoritative when present.
    stream = stream_hint(epoch_hint) || stream_hint(subscription)

    # F-4: expand a bare sub-<consumer> to the hinted stream's full
    # form so canonical checkpoint rows (subscription =
    # event-currents/<stream>/sub-<consumer>) match, not only legacy
    # bare rows.
    full_form =
      if is_binary(stream) and valid_segment?(stream) and is_binary(bare),
        do: ["event-currents/#{stream}/#{bare}"],
        else: []

    forms = Enum.uniq([subscription, bare] ++ full_form)

    # F-4: a bare `sub-<consumer>` carries no stream, so it can
    # never be stream-scoped — matching full-form rows by suffix
    # would share a predecessor sequence across every stream with
    # the same consumer. Fail closed (match nothing) unless an
    # epoch hint or a full-form subscription supplies the stream.
    sub_sql = "(" <> Enum.map_join(forms, " OR ", &"subscription = #{lit(&1)}") <> ")"

    # F-24: fail closed unless a valid stream scope is derivable.
    # An epoch hint, when present, is authoritative even if invalid;
    # otherwise the subscription itself must supply a valid stream
    # (a bare sub-<consumer> with no hint can never be scoped, and
    # an invalid stream segment must never fall through to the
    # unfiltered subscription-only SQL).
    hint_stream = stream_hint(epoch_hint)
    scoped_stream = hint_stream || stream

    cond do
      is_binary(epoch_hint) and epoch_hint != "" and is_nil(hint_stream) ->
        sub_sql <> " AND 1 = 0"

      is_binary(scoped_stream) and valid_segment?(scoped_stream) ->
        prefix = "event-currents/#{scoped_stream}/"
        sub_sql <> " AND substr(epoch_node_id, 1, #{String.length(prefix)}) = #{lit(prefix)}"

      true ->
        sub_sql <> " AND 1 = 0"
    end
  end

  @doc """
  True when a checkpoint row is proven: its receipt and outcome rows
  exist and bind this epoch/sequences. A row-only predecessor (e.g.
  seeded but never landed, or written directly) is not proven and
  must not be trusted as a successor's predecessor (F-2).
  """
  def proven_predecessor?(row) when is_map(row) do
    epoch = row["epoch_node_id"]
    receipt_id = row["receipt_id"]
    expected_ref = "checkpoint:#{epoch}@consumer_seq=#{row["consumer_seq"]}"

    with true <- landed?(epoch),
         {:ok, outcome} <- Store.fetch_outcome(receipt_id),
         true <- outcome["node_id"] == epoch and outcome["episode_id"] == epoch and
                   outcome["verdict"] == "pass" and outcome["scorer_kind"] in ["verifier", "gate"] and
                   expected_ref in (outcome["evidence_refs"] || []),
         {:ok, receipt} <- Ledger.fetch_receipt(receipt_id),
         true <- receipt["tool"] == "event-currents.checkpoint" and receipt["outcome"] == "pass" and
                   receipt["correlation_id"] == epoch,
         {:ok, detail} <- Jason.decode(receipt["detail"] || ""),
         # F-56: both sides must be non-negative integers — nil == nil never proves.
         true <- is_integer(row["stream_seq"]) and row["stream_seq"] >= 0 and
                   is_integer(row["consumer_seq"]) and row["consumer_seq"] >= 0 and
                   detail["epoch_node_id"] == epoch and
                   detail["subscription"] in [row["subscription"], bare_subscription(row["subscription"])] and
                   is_integer(detail["observed_stream_seq"]) and is_integer(detail["observed_consumer_seq"]) and
                   detail["observed_stream_seq"] == row["stream_seq"] and
                   detail["observed_consumer_seq"] == row["consumer_seq"] do
      true
    else
      _ -> false
    end
  end

  def proven_predecessor?(_row), do: false

  @doc "True only with positive LAND proof for this epoch: a LAND transition or a landed snapshot. Seeded-but-unlanded rows are not landed."
  def landed?(epoch) when is_binary(epoch) and epoch != "" do
    from_transition =
      case Ledger.transitions(epoch) do
        {:ok, transitions} -> Enum.any?(transitions, &(&1["event"] == "LAND"))
        _ -> false
      end

    # Canonical landed test (F-3): the snapshot state column /
    # persisted value only — never "status" alone. Checkpoint's
    # not_landed?/1 mirrors exactly this source via snapshot_landed?/1.
    from_snapshot = snapshot_landed?(epoch)

    from_transition or from_snapshot
  end

  def landed?(_epoch), do: false

  @doc "Canonical snapshot landed test (F-3): state column or persisted value is \"landed\" — the single source both landed?/1 and Checkpoint.not_landed?/1 use."
  def snapshot_landed?(epoch) when is_binary(epoch) do
    case Ledger.fetch_snapshot_row(epoch) do
      {:ok, {state, snapshot}} -> state == "landed" or snapshot["value"] == "landed"
      _ -> false
    end
  end

  def snapshot_landed?(_epoch), do: false

  # F-59: an invalid stream segment is no hint at all (fail closed downstream).
  defp stream_hint(value) when is_binary(value) do
    case String.split(value, "/") do
      ["event-currents", stream, _leaf] -> if valid_segment?(stream), do: stream, else: nil
      _ -> nil
    end
  end

  defp stream_hint(_value), do: nil

  defp valid_limit(limit) when is_integer(limit) and limit >= 0, do: {:ok, limit}

  defp valid_limit(limit) when is_binary(limit) do
    case Integer.parse(limit) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> {:error, :invalid_limit}
    end
  end

  defp valid_limit(_limit), do: {:error, :invalid_limit}

  # F-27: never disclose the plaintext owner on read — return its
  # sha256 (graphs store the same hash); hash comparison in
  # owner_authorized?/2 still works, the secret-adjacent name does not leak.
  defp owner_on_read(owner) when is_binary(owner) and owner != "" do
    if Regex.match?(~r/^[0-9a-f]{64}$/, owner),
      do: owner,
      else: Base.encode16(:crypto.hash(:sha256, owner), case: :lower)
  end

  defp owner_on_read(owner), do: owner

  defp stream_from_row([stream_id, subject_pattern, schema_ref, retention, graph_id, owner, defined_at]) do
    %{
      "stream_id" => stream_id,
      "subject_pattern" => subject_pattern,
      "schema_ref" => schema_ref,
      "retention" => retention,
      "graph_id" => graph_id,
      "owner" => owner_on_read(owner),
      "defined_at" => defined_at
    }
  end

  # Legacy 6-column rows (pre-owner tables read before migration).
  defp stream_from_row([stream_id, subject_pattern, schema_ref, retention, graph_id, defined_at]) do
    %{
      "stream_id" => stream_id,
      "subject_pattern" => subject_pattern,
      "schema_ref" => schema_ref,
      "retention" => retention,
      "graph_id" => graph_id,
      "owner" => "",
      "defined_at" => defined_at
    }
  end

  defp checkpoint_from_row([epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id]) do
    %{
      "epoch_node_id" => epoch_node_id,
      # F-7: canonical full form on read, so legacy bare rows share the
      # identity (and comparisons) of full-form rows.
      "subscription" => full_subscription(epoch_node_id, subscription),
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
  # F-50: sequences must be >= 0 — negatives fail closed, never SQL.
  defp num(value, _field) when is_integer(value) and value >= 0, do: {:ok, Integer.to_string(value)}
  defp num(value, field) when is_integer(value), do: {:error, {:invalid_integer, field}}

  # F-9: proven sequences must be integers, exactly as Checkpoint.verify/1
  # requires — a binary "100" is rejected here too, never accepted in one
  # path and failed in another.
  defp num(value, field) when is_binary(value), do: {:error, {:invalid_integer, field}}

  defp num(_value, field), do: {:error, {:invalid_integer, field}}

  # F-56: negative sequences are corrupt, never a proven integer.
  defp to_int(n) when is_integer(n) and n >= 0, do: n
  defp to_int(n) when is_integer(n), do: nil
  # F-8/F-12: a non-integral float is corrupt, never truncated into a
  # fabricated proven sequence; an exactly-integral float (JSON 100.0)
  # is the same integer.
  defp to_int(n) when is_float(n) do
    t = trunc(n)
    if t == n, do: t, else: nil
  end

  # NULL/unparseable sequences stay nil (corrupt/absent) — never a
  # fabricated proven 0.
  defp to_int(n) when is_binary(n) do
    case Integer.parse(n) do
      {parsed, ""} when parsed >= 0 -> parsed
      _ -> nil
    end
  end

  defp to_int(_other), do: nil
end
