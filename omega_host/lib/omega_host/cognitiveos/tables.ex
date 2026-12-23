defmodule OmegaHost.Cognitiveos.Tables do
  @moduledoc """
  The durable form of the CognitiveOS tables (SPEC §8.1): the four
  insert-only tables of `kernel/storage.sql`, adapted to the host's
  Databend DDL style — the Spacetime twin's pattern of
  `CREATE TABLE IF NOT EXISTS` statements with `VARCHAR` columns
  (Databend enforces no primary keys; key discipline is the
  writer's, exactly as the ledger's snapshot convention).

  Additive only: no baseline Continuum Kernel table and no Spacetime
  table is altered, no column is ever changed (SPEC §14). The tables
  are insert-only (I11); the SQL surface here has inserts and reads,
  no update and no delete.

    * `continuum_cognitiveos_superpositions` — one row per
      superposition generation, keyed by `superposition_id`;
    * `continuum_cognitiveos_snapshots` — one row per recorded
      weight vector, keyed by `(superposition_id, snapshot_seq)`;
    * `continuum_cognitiveos_emergences` — one row per emergence,
      keyed by the deterministic `emergence_id`;
    * `continuum_cognitiveos_reports` — the optional report cache.

  Flow: no new stream, no new subjects (§8.3) — nothing here
  publishes.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Cognitiveos.Canonical

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_cognitiveos_superpositions (
        superposition_id   VARCHAR NOT NULL,
        graph_id           VARCHAR,
        node_id            VARCHAR,
        generation         BIGINT,
        supersedes         VARCHAR,
        opened_at_cut_json VARCHAR,
        opened_seq         BIGINT,
        branches_json      VARCHAR,
        recorded_at        VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_cognitiveos_snapshots (
        superposition_id VARCHAR NOT NULL,
        snapshot_seq     BIGINT NOT NULL,
        cut_json         VARCHAR,
        batch_json       VARCHAR,
        weights_json     VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_cognitiveos_emergences (
        emergence_id          VARCHAR NOT NULL,
        superposition_id      VARCHAR,
        node_id               VARCHAR,
        graph_id              VARCHAR,
        kind                  VARCHAR,
        transition_seq        BIGINT,
        emerged_branch_id     VARCHAR,
        emerged_state         VARCHAR,
        question              VARCHAR,
        evidence_ref          VARCHAR,
        weights_json          VARCHAR,
        decision_trace_json   VARCHAR,
        spacetime_collapse_id VARCHAR,
        spacetime_assembly_id VARCHAR,
        emergence_receipt_id  VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_cognitiveos_reports (
        superposition_id VARCHAR NOT NULL,
        snapshot_seq     BIGINT NOT NULL,
        report_kind      VARCHAR,
        report_json      VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The four table names, in DDL order."
  def tables,
    do: [
      "continuum_cognitiveos_superpositions",
      "continuum_cognitiveos_snapshots",
      "continuum_cognitiveos_emergences",
      "continuum_cognitiveos_reports"
    ]

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    try do
      Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
        case normalize_exec(Ledger.exec(stmt)) do
          :ok -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)
    rescue
      e -> {:error, {:ledger_error, Exception.message(e)}}
    end
  end

  # F73/F78: pin the Ledger.exec return contract at this seam.
  defp normalize_exec(:ok), do: :ok
  defp normalize_exec({:ok, _}), do: :ok
  defp normalize_exec({:error, _} = error), do: error
  defp normalize_exec(other), do: {:error, other}

  # ------------------------------------------------------------------
  # Pure row builders (the shape the inserts write; testable with the
  # plane disabled)

  @doc "Build a `continuum_cognitiveos_superpositions` row from a superposition artefact."
  def superposition_row(sup, recorded_at \\ nil) do
    %{
      "superposition_id" => sup["superposition_id"],
      "graph_id" => sup["graph_id"],
      "node_id" => sup["node_id"],
      "generation" => sup["generation"],
      "supersedes" => sup["supersedes"],
      "opened_at_cut_json" => Canonical.encode(sup["opened_at_cut"]),
      "opened_seq" => sup["opened_seq"],
      "branches_json" => Canonical.encode(opened_branches(sup)),
      "recorded_at" => recorded_at || Continuum.iso_now()
    }
  end

  # The opened artefact records each branch's seed (§8.2 canonical form).
  defp opened_branches(sup) do
    Enum.map(sup["branches"], fn b ->
      %{
        "branch_id" => b["branch_id"],
        "candidate_state" => b["candidate_state"],
        "label" => b["label"],
        "seed_weight" => b["seed_weight"]
      }
    end)
  end

  @doc "Build a `continuum_cognitiveos_snapshots` row from a snapshot row."
  def snapshot_row(snapshot) do
    %{
      "superposition_id" => snapshot["superposition_id"],
      "snapshot_seq" => snapshot["snapshot_seq"],
      "cut_json" => Canonical.encode(snapshot["cut"]),
      "batch_json" => Canonical.encode(snapshot["batch"]),
      "weights_json" => Canonical.encode(snapshot["weights"])
    }
  end

  @doc "Build a `continuum_cognitiveos_emergences` row from an emergence record."
  def emergence_row(record) do
    %{
      "emergence_id" => record["emergence_id"],
      "superposition_id" => record["superposition_id"],
      "node_id" => record["node_id"],
      "graph_id" => record["graph_id"],
      "kind" => record["kind"],
      "transition_seq" => record["transition_seq"],
      "emerged_branch_id" => record["emerged_branch_id"],
      "emerged_state" => record["emerged_state"],
      "question" => record["question"],
      "evidence_ref" => record["evidence_ref"],
      "weights_json" => Canonical.encode(record["weights_at_emergence"]),
      "decision_trace_json" => Canonical.encode(record["decision_trace"]),
      "spacetime_collapse_id" => record["spacetime_collapse_id"],
      "spacetime_assembly_id" => record["spacetime_assembly_id"],
      "emergence_receipt_id" => record["emergence_receipt_id"]
    }
  end

  @doc "Build a `continuum_cognitiveos_reports` row."
  def report_row(report) do
    %{
      "superposition_id" => report["superposition_id"],
      "snapshot_seq" => report["snapshot_seq"],
      "report_kind" => report["report_kind"],
      "report_json" => Canonical.encode(report["report"])
    }
  end

  # ------------------------------------------------------------------
  # Ledger-backed writes (insert-only; the plane seam is Ledger)

  @doc "Insert a superposition row; a no-op returning `:already_recorded` when the id exists."
  def insert_superposition(sup) do
    with {:ok, _} <- valid_int_fields(sup, ["generation", "opened_seq"]) do
      try do
        insert_superposition_checked(sup)
      rescue
        e in ArgumentError -> {:error, {:invalid_row, e.message}}
        e -> {:error, {:ledger_error, Exception.message(e)}}
      end
    end
  end

  defp insert_superposition_checked(sup) do
    row = Map.delete(superposition_row(sup), "recorded_at")

    case fetch_superposition(sup["superposition_id"]) do
      {:ok, existing} ->
        if Map.delete(existing, "recorded_at") == row,
          do: :already_recorded,
          else: {:error, {:conflicting_row, sup["superposition_id"]}}

      :none ->
        case normalize_exec(Ledger.exec(insert_superposition_sql(sup))) do
          :ok -> :inserted
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  def fetch_superposition(superposition_id)
      when is_binary(superposition_id) and String.valid?(superposition_id) do
    case Ledger.query(fetch_superposition_sql(superposition_id)) do
      {:ok, rows} ->
        fetch_single(rows, superposition_id, fn [id, graph_id, node_id, generation, supersedes, opened_at_cut_json, opened_seq, branches_json, recorded_at] ->
          %{
            "superposition_id" => id,
            "graph_id" => graph_id,
            "node_id" => node_id,
            "generation" => to_int_or(generation),
            "supersedes" => supersedes,
            "opened_at_cut_json" => opened_at_cut_json,
            "opened_seq" => to_int_or(opened_seq),
            "branches_json" => branches_json,
            "recorded_at" => recorded_at
          }
        end)

      {:error, _} = error ->
        error
    end
  end

  def fetch_superposition(superposition_id),
    do: {:error, {:invalid_superposition_id, superposition_id}}

  @doc "Insert a snapshot row; a no-op returning `:already_recorded` when the key exists."
  def insert_snapshot(snapshot) do
    with {:ok, _} <- valid_int_fields(snapshot, ["snapshot_seq"]) do
      try do
        case fetch_snapshot(snapshot["superposition_id"], snapshot["snapshot_seq"]) do
          {:ok, existing} ->
            if existing == snapshot_row(snapshot),
              do: :already_recorded,
              else:
                {:error,
                 {:conflicting_row, {snapshot["superposition_id"], snapshot["snapshot_seq"]}}}

          :none ->
            normalize_exec(Ledger.exec(insert_snapshot_sql(snapshot)))

          {:error, _} = error ->
            error
        end
      rescue
        e in ArgumentError -> {:error, {:invalid_row, e.message}}
        e -> {:error, {:ledger_error, Exception.message(e)}}
      end
    end
  end

  def fetch_snapshot(superposition_id, snapshot_seq)
      when is_binary(superposition_id) and String.valid?(superposition_id) and
             is_integer(snapshot_seq) do
    case Ledger.query(fetch_snapshot_sql(superposition_id, snapshot_seq)) do
      {:ok, rows} ->
        fetch_single(rows, {superposition_id, snapshot_seq}, fn [id, seq, cut_json, batch_json, weights_json] ->
          %{
            "superposition_id" => id,
            "snapshot_seq" => to_int_or(seq),
            "cut_json" => cut_json,
            "batch_json" => batch_json,
            "weights_json" => weights_json
          }
        end)

      {:error, _} = error ->
        error
    end
  end

  def fetch_snapshot(superposition_id, snapshot_seq) do
    if is_integer(snapshot_seq) do
      {:error, {:invalid_superposition_id, superposition_id}}
    else
      {:error, {:invalid_snapshot_seq, snapshot_seq}}
    end
  end

  @doc "Insert an emergence row (insert-only; a retry after a partial live failure is a no-op)."
  def insert_emergence(record) do
    with {:ok, _} <- valid_int_fields(record, ["transition_seq"]) do
      try do
        insert_emergence_checked(record)
      rescue
        e in ArgumentError -> {:error, {:invalid_row, e.message}}
        e -> {:error, {:ledger_error, Exception.message(e)}}
      end
    end
  end

  defp insert_emergence_checked(record) do
    case fetch_emergence(record["emergence_id"]) do
      {:ok, existing} ->
        if existing == emergence_row(record),
          do: :already_recorded,
          else: {:error, {:conflicting_row, record["emergence_id"]}}

      :none -> normalize_exec(Ledger.exec(insert_emergence_sql(record)))
      {:error, _} = error -> error
    end
  end

  def fetch_emergence(emergence_id)
      when is_binary(emergence_id) and String.valid?(emergence_id) do
    case Ledger.query(fetch_emergence_sql(emergence_id)) do
      {:ok, rows} ->
        fetch_single(rows, emergence_id, fn [id, sup_id, node_id, graph_id, kind, transition_seq, emerged_branch_id, emerged_state, question, evidence_ref, weights_json, decision_trace_json, spacetime_collapse_id, spacetime_assembly_id, emergence_receipt_id] ->
          %{
            "emergence_id" => id,
            "superposition_id" => sup_id,
            "node_id" => node_id,
            "graph_id" => graph_id,
            "kind" => kind,
            "transition_seq" => to_int_or(transition_seq),
            "emerged_branch_id" => emerged_branch_id,
            "emerged_state" => emerged_state,
            "question" => question,
            "evidence_ref" => evidence_ref,
            "weights_json" => weights_json,
            "decision_trace_json" => decision_trace_json,
            "spacetime_collapse_id" => spacetime_collapse_id,
            "spacetime_assembly_id" => spacetime_assembly_id,
            "emergence_receipt_id" => emergence_receipt_id
          }
        end)

      {:error, _} = error ->
        error
    end
  end

  def fetch_emergence(emergence_id),
    do: {:error, {:invalid_emergence_id, emergence_id}}

  @doc "Insert a report row; a no-op returning `:already_recorded` when the identical row exists."
  def insert_report(report) do
    with {:ok, _} <- valid_int_fields(report, ["snapshot_seq"]) do
      try do
        case fetch_report(report["superposition_id"], report["snapshot_seq"], report["report_kind"]) do
          {:ok, existing} ->
            if existing == report_row(report),
              do: :already_recorded,
              else:
                {:error,
                 {:conflicting_row,
                  {report["superposition_id"], report["snapshot_seq"], report["report_kind"]}}}

          :none ->
            normalize_exec(Ledger.exec(insert_report_sql(report)))

          {:error, _} = error ->
            error
        end
      rescue
        e in ArgumentError -> {:error, {:invalid_row, e.message}}
        e -> {:error, {:ledger_error, Exception.message(e)}}
      end
    end
  end

  def fetch_report(superposition_id, snapshot_seq),
    do: {:error, {:report_kind_required, {superposition_id, snapshot_seq}}}

  def fetch_report(superposition_id, snapshot_seq, report_kind)
      when is_binary(superposition_id) and String.valid?(superposition_id) and
             is_integer(snapshot_seq) and
             is_binary(report_kind) and String.valid?(report_kind) and report_kind != "" do
    case Ledger.query(fetch_report_sql(superposition_id, snapshot_seq, report_kind)) do
      {:ok, rows} ->
        fetch_single(rows, {superposition_id, snapshot_seq, report_kind}, fn [id, seq, kind, report_json] ->
          %{
            "superposition_id" => id,
            "snapshot_seq" => to_int_or(seq),
            "report_kind" => kind,
            "report_json" => report_json
          }
        end)

      {:error, _} = error ->
        error
    end
  end

  def fetch_report(superposition_id, snapshot_seq, report_kind) do
    cond do
      not is_integer(snapshot_seq) ->
        {:error, {:invalid_snapshot_seq, snapshot_seq}}

      not (is_binary(superposition_id) and String.valid?(superposition_id)) ->
        {:error, {:invalid_superposition_id, superposition_id}}

      true ->
        {:error, {:invalid_report_kind, report_kind}}
    end
  end

  # Databend has no PK, so duplicate rows for one key are possible; a
  # second, conflicting row must surface instead of being ignored
  # behind the first. Identical duplicates collapse to that row.
  defp fetch_single([], _key, _convert), do: :none

  defp fetch_single([first | _rest] = rows, key, convert) do
    try do
      converted = Enum.map(rows, convert)
      first_converted = hd(converted)

      if Enum.all?(converted, &(&1 == first_converted)) do
        {:ok, first_converted}
      else
        {:error, {:conflicting_duplicate_row, key}}
      end
    rescue
      e -> {:error, {:malformed_row, {key, Exception.message(e)}}}
    end
  end

  # Strict: only a true integer (or its exact decimal text) converts.
  # A float or partial numeric string passes through unchanged, so it
  # can never `==` the intended integer row on the insert path.
  defp to_int_or(value) when is_integer(value), do: value
  defp to_int_or(nil), do: nil

  defp to_int_or(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> value
    end
  end

  defp to_int_or(value) when is_float(value) do
    if value == trunc(value), do: trunc(value), else: value
  end

  defp to_int_or(value), do: value

  defp valid_int_fields(map, fields) when is_map(map) do
    Enum.reduce_while(fields, {:ok, map}, fn field, _acc ->
      value = Map.get(map, field)

      if is_integer(value) do
        {:cont, {:ok, map}}
      else
        {:halt, {:error, {:invalid_numeric_field, {field, value}}}}
      end
    end)
  end

  defp valid_int_fields(other, _fields), do: {:error, {:invalid_numeric_field, other}}

  # ------------------------------------------------------------------
  # Pure SQL builders — the exact statements the inserts/fetch run,
  # exposed so tests can verify column lists against the DDL and
  # literal encoding without a live plane.

  def insert_superposition_sql(sup) do
    row = superposition_row(sup)

    "INSERT INTO continuum_cognitiveos_superpositions (superposition_id, graph_id, node_id, " <>
      "generation, supersedes, opened_at_cut_json, opened_seq, branches_json, recorded_at) VALUES (" <>
      "#{lit(row["superposition_id"])}, #{lit(row["graph_id"])}, #{lit(row["node_id"])}, " <>
      "#{num(row["generation"])}, #{lit(row["supersedes"])}, #{lit(row["opened_at_cut_json"])}, " <>
      "#{num(row["opened_seq"])}, #{lit(row["branches_json"])}, #{lit(row["recorded_at"])})"
  end

  def fetch_superposition_sql(superposition_id) do
    "SELECT superposition_id, graph_id, node_id, generation, supersedes, opened_at_cut_json, opened_seq, " <>
      "branches_json, recorded_at FROM continuum_cognitiveos_superpositions " <>
      "WHERE superposition_id = #{lit(superposition_id)}"
  end

  def insert_snapshot_sql(snapshot) do
    row = snapshot_row(snapshot)

    "INSERT INTO continuum_cognitiveos_snapshots (superposition_id, snapshot_seq, cut_json, " <>
      "batch_json, weights_json) VALUES (#{lit(row["superposition_id"])}, #{num(row["snapshot_seq"])}, " <>
      "#{lit(row["cut_json"])}, #{lit(row["batch_json"])}, #{lit(row["weights_json"])})"
  end

  def fetch_snapshot_sql(superposition_id, snapshot_seq) do
    "SELECT superposition_id, snapshot_seq, cut_json, batch_json, weights_json " <>
      "FROM continuum_cognitiveos_snapshots " <>
      "WHERE superposition_id = #{lit(superposition_id)} AND snapshot_seq = #{num(snapshot_seq)}"
  end

  def insert_emergence_sql(record) do
    row = emergence_row(record)

    "INSERT INTO continuum_cognitiveos_emergences (emergence_id, superposition_id, node_id, graph_id, " <>
      "kind, transition_seq, emerged_branch_id, emerged_state, question, evidence_ref, weights_json, " <>
      "decision_trace_json, spacetime_collapse_id, spacetime_assembly_id, emergence_receipt_id) VALUES (" <>
      "#{lit(row["emergence_id"])}, #{lit(row["superposition_id"])}, #{lit(row["node_id"])}, " <>
      "#{lit(row["graph_id"])}, #{lit(row["kind"])}, #{num(row["transition_seq"])}, " <>
      "#{lit(row["emerged_branch_id"])}, #{lit(row["emerged_state"])}, #{lit(row["question"])}, " <>
      "#{lit(row["evidence_ref"])}, #{lit(row["weights_json"])}, #{lit(row["decision_trace_json"])}, " <>
      "#{lit(row["spacetime_collapse_id"])}, #{lit(row["spacetime_assembly_id"])}, #{lit(row["emergence_receipt_id"])})"
  end

  def fetch_emergence_sql(emergence_id) do
    "SELECT emergence_id, superposition_id, node_id, graph_id, kind, transition_seq, emerged_branch_id, " <>
      "emerged_state, question, evidence_ref, weights_json, decision_trace_json, spacetime_collapse_id, " <>
      "spacetime_assembly_id, emergence_receipt_id FROM continuum_cognitiveos_emergences " <>
      "WHERE emergence_id = #{lit(emergence_id)}"
  end

  def fetch_report_sql(superposition_id, snapshot_seq), do: fetch_report_sql(superposition_id, snapshot_seq, nil)

  def fetch_report_sql(superposition_id, snapshot_seq, report_kind) do
    kind_clause = if report_kind == nil, do: "", else: " AND report_kind = #{lit(report_kind)}"

    "SELECT superposition_id, snapshot_seq, report_kind, report_json " <>
      "FROM continuum_cognitiveos_reports " <>
      "WHERE superposition_id = #{lit(superposition_id)} AND snapshot_seq = #{num(snapshot_seq)}#{kind_clause}"
  end

  def insert_report_sql(report) do
    row = report_row(report)

    "INSERT INTO continuum_cognitiveos_reports (superposition_id, snapshot_seq, report_kind, report_json) " <>
      "VALUES (#{lit(row["superposition_id"])}, #{num(row["snapshot_seq"])}, #{lit(row["report_kind"])}, " <>
      "#{lit(row["report_json"])})"
  end

  # ------------------------------------------------------------------
  # String literals are hex-encoded UTF-8 bytes, never interpolated
  # raw: `CAST(unhex('<hex>') AS VARCHAR)` contains only [0-9a-f] in
  # the literal itself, so quotes, backslashes and control bytes in
  # node/graph/branch/question/JSON values cannot break out of the
  # literal or be corrupted by escape-rule mismatches.
  defp lit(nil), do: "NULL"

  # Empty string is an ordinary SQL literal: unhex('') may be rejected
  # or read back as NULL, collapsing "" with nil on the fetch compare.
  defp lit(""), do: "''"

  defp lit(value) when is_binary(value) do
    if String.valid?(value) do
      hex = value |> Base.encode16(case: :lower)
      "CAST(unhex('#{hex}') AS VARCHAR)"
    else
      raise ArgumentError, "SQL string literal requires valid UTF-8, got: #{inspect(value)}"
    end
  end

  defp lit(value),
    do: raise(ArgumentError, "SQL string literal requires a string or nil, got: #{inspect(value)}")

  defp num(value) when is_integer(value), do: Integer.to_string(value)

  defp num(value),
    do: raise(ArgumentError, "SQL numeric literal requires an integer, got: #{inspect(value)}")
end
