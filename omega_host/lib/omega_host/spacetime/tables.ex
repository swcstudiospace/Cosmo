defmodule OmegaHost.Spacetime.Tables do
  @moduledoc """
  The durable form of the Spacetime tables (SPEC §11): the three
  insert-only tables of `kernel/storage.sql`, adapted to the host's
  Databend DDL style — the Learning Store's pattern of
  `CREATE TABLE IF NOT EXISTS` statements with `VARCHAR` columns and
  host-supplied ISO-8601 timestamps (Databend enforces no primary
  keys; key discipline is the writer's, exactly as the ledger's
  snapshot convention).

  Additive only: no baseline Continuum Kernel table is altered, no
  column is ever changed (SPEC §15). The tables are insert-only
  (I8); the SQL surface here has inserts and reads, no update and
  no delete.

    * `continuum_spacetime_assemblies` — one row per recorded field,
      keyed by `assembly_id`; re-insert of the same id is a no-op
      (§6.1), guarded by the existence check in `insert_assembly/1`;
    * `continuum_spacetime_collapses` — one row per collapse, keyed
      by the deterministic `collapse_id`;
    * `continuum_spacetime_marks` — one row per re-assembly mark.

  Flow: no new stream, no new subjects (§11) — nothing here
  publishes.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Spacetime.Canonical
  alias OmegaHost.Spacetime.Kernel

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_assemblies (
        assembly_id      VARCHAR NOT NULL,
        graph_id         VARCHAR,
        node_id          VARCHAR,
        cut_json         VARCHAR,
        cut_hash         VARCHAR,
        params_hash      VARCHAR,
        assembly_version VARCHAR,
        reconciliation   VARCHAR,
        field_json       VARCHAR,
        recorded_at      VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_collapses (
        collapse_id         VARCHAR NOT NULL,
        node_id             VARCHAR,
        graph_id            VARCHAR,
        kind                VARCHAR,
        assembly_id         VARCHAR,
        transition_seq      BIGINT,
        question            VARCHAR,
        evidence_ref        VARCHAR,
        collapse_receipt_id VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_spacetime_marks (
        node_id                VARCHAR NOT NULL,
        changed_provenance_ref VARCHAR,
        change_kind            VARCHAR,
        detected_at_cut_json   VARCHAR
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The three table names, in DDL order."
  def tables,
    do: [
      "continuum_spacetime_assemblies",
      "continuum_spacetime_collapses",
      "continuum_spacetime_marks"
    ]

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
  # plane disabled)

  @doc "Build a `continuum_spacetime_assemblies` row from a field."
  def assembly_row(field, recorded_at \\ nil) do
    %{
      "assembly_id" => field["assembly_id"],
      "graph_id" => field["graph_id"],
      "node_id" => field["node_id"],
      "cut_json" => Canonical.encode(Kernel.sort_cut(field["cut"])),
      "cut_hash" => field["cut_hash"],
      "params_hash" => field["params_hash"],
      "assembly_version" => field["assembly_version"],
      "reconciliation" => field["reconciliation"],
      "field_json" => Kernel.canonical_field(field),
      "recorded_at" => recorded_at || Continuum.iso_now()
    }
  end

  @doc "Build a `continuum_spacetime_collapses` row from a collapse record."
  def collapse_row(record) do
    %{
      "collapse_id" => record["collapse_id"],
      "node_id" => record["node_id"],
      "graph_id" => record["graph_id"],
      "kind" => record["kind"],
      "assembly_id" => record["assembly_id"],
      "transition_seq" => record["transition_seq"],
      "question" => record["question"],
      "evidence_ref" => record["evidence_ref"],
      "collapse_receipt_id" => record["collapse_receipt_id"]
    }
  end

  @doc "Build a `continuum_spacetime_marks` row from a mark."
  def mark_row(mark) do
    %{
      "node_id" => mark["node_id"],
      "changed_provenance_ref" => Canonical.encode(mark["changed_provenance_ref"]),
      "change_kind" => mark["change_kind"],
      "detected_at_cut_json" => Canonical.encode(Kernel.sort_cut(mark["detected_at_cut"]))
    }
  end

  # ------------------------------------------------------------------
  # Ledger-backed writes (insert-only; the plane seam is Ledger)

  @doc "Insert an assembly row; a no-op returning `:already_recorded` when the id exists (§6.1)."
  def insert_assembly(field) do
    case fetch_assembly(field["assembly_id"]) do
      {:ok, _existing} ->
        :already_recorded

      :none ->
        row = assembly_row(field)

        Ledger.exec(
          "INSERT INTO continuum_spacetime_assemblies (assembly_id, graph_id, node_id, cut_json, " <>
            "cut_hash, params_hash, assembly_version, reconciliation, field_json, recorded_at) VALUES (" <>
            "#{lit(row["assembly_id"])}, #{lit(row["graph_id"])}, #{lit(row["node_id"])}, " <>
            "#{lit(row["cut_json"])}, #{lit(row["cut_hash"])}, #{lit(row["params_hash"])}, " <>
            "#{lit(row["assembly_version"])}, #{lit(row["reconciliation"])}, #{lit(row["field_json"])}, " <>
            "#{lit(row["recorded_at"])})"
        )
        |> case do
          :ok -> :inserted
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  def fetch_assembly(assembly_id) do
    case Ledger.query(
           "SELECT assembly_id, field_json FROM continuum_spacetime_assemblies " <>
             "WHERE assembly_id = #{lit(assembly_id)}"
         ) do
      {:ok, [[_id, field_json] | _]} -> {:ok, Jason.decode!(field_json)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Insert a collapse row (insert-only; the caller has already refused duplicates in the store)."
  def insert_collapse(record) do
    row = collapse_row(record)

    Ledger.exec(
      "INSERT INTO continuum_spacetime_collapses (collapse_id, node_id, graph_id, kind, assembly_id, " <>
        "transition_seq, question, evidence_ref, collapse_receipt_id) VALUES (" <>
        "#{lit(row["collapse_id"])}, #{lit(row["node_id"])}, #{lit(row["graph_id"])}, #{lit(row["kind"])}, " <>
        "#{lit(row["assembly_id"])}, #{num(row["transition_seq"])}, #{lit(row["question"])}, " <>
        "#{lit(row["evidence_ref"])}, #{lit(row["collapse_receipt_id"])})"
    )
  end

  @doc "Insert a mark row (insert-only)."
  def insert_mark(mark) do
    row = mark_row(mark)

    Ledger.exec(
      "INSERT INTO continuum_spacetime_marks (node_id, changed_provenance_ref, change_kind, " <>
        "detected_at_cut_json) VALUES (#{lit(row["node_id"])}, #{lit(row["changed_provenance_ref"])}, " <>
        "#{lit(row["change_kind"])}, #{lit(row["detected_at_cut_json"])})"
    )
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp num(value) when is_integer(value), do: Integer.to_string(value)
end
