defmodule CosmoHost.Cognitiveos.Tables do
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

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Cognitiveos.Canonical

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
        branches_json      VARCHAR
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

  @doc "Build a `continuum_cognitiveos_superpositions` row from a superposition artefact."
  def superposition_row(sup) do
    %{
      "superposition_id" => sup["superposition_id"],
      "graph_id" => sup["graph_id"],
      "node_id" => sup["node_id"],
      "generation" => sup["generation"],
      "supersedes" => sup["supersedes"],
      "opened_at_cut_json" => Canonical.encode(sup["opened_at_cut"]),
      "opened_seq" => sup["opened_seq"],
      "branches_json" => Canonical.encode(opened_branches(sup))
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
    case fetch_superposition(sup["superposition_id"]) do
      {:ok, _existing} ->
        :already_recorded

      :none ->
        row = superposition_row(sup)

        Ledger.exec(
          "INSERT INTO continuum_cognitiveos_superpositions (superposition_id, graph_id, node_id, " <>
            "generation, supersedes, opened_at_cut_json, opened_seq, branches_json) VALUES (" <>
            "#{lit(row["superposition_id"])}, #{lit(row["graph_id"])}, #{lit(row["node_id"])}, " <>
            "#{num(row["generation"])}, #{lit(row["supersedes"])}, #{lit(row["opened_at_cut_json"])}, " <>
            "#{num(row["opened_seq"])}, #{lit(row["branches_json"])})"
        )
        |> case do
          :ok -> :inserted
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  def fetch_superposition(superposition_id) do
    case Ledger.query(
           "SELECT superposition_id, branches_json FROM continuum_cognitiveos_superpositions " <>
             "WHERE superposition_id = #{lit(superposition_id)}"
         ) do
      {:ok, [[_id, _branches] | _]} -> {:ok, superposition_id}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Insert a snapshot row; a no-op returning `:already_recorded` when the key exists."
  def insert_snapshot(snapshot) do
    case fetch_snapshot(snapshot["superposition_id"], snapshot["snapshot_seq"]) do
      {:ok, _existing} ->
        :already_recorded

      :none ->
        row = snapshot_row(snapshot)

        Ledger.exec(
          "INSERT INTO continuum_cognitiveos_snapshots (superposition_id, snapshot_seq, cut_json, " <>
            "batch_json, weights_json) VALUES (#{lit(row["superposition_id"])}, #{num(row["snapshot_seq"])}, " <>
            "#{lit(row["cut_json"])}, #{lit(row["batch_json"])}, #{lit(row["weights_json"])})"
        )

      {:error, _} = error ->
        error
    end
  end

  def fetch_snapshot(superposition_id, snapshot_seq) do
    case Ledger.query(
           "SELECT superposition_id, snapshot_seq FROM continuum_cognitiveos_snapshots " <>
             "WHERE superposition_id = #{lit(superposition_id)} AND snapshot_seq = #{num(snapshot_seq)}"
         ) do
      {:ok, [[_id, _seq] | _]} -> {:ok, {superposition_id, snapshot_seq}}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc """
  Insert an emergence row. A stored `emergence_id` is
  `{:error, "duplicate_emergence"}` (I11).
  """
  def insert_emergence(record) do
    with :ok <- check_emergence_absent(record["emergence_id"]), do: write_emergence(record)
  end

  @doc """
  `:ok` when the table holds no row for `emergence_id`. The in-memory
  store does not survive a restart, so the table is asked (I11).
  """
  def check_emergence_absent(emergence_id) do
    Ledger.query(
      "SELECT emergence_id FROM continuum_cognitiveos_emergences " <>
        "WHERE emergence_id = #{lit(emergence_id)}"
    )
    |> emergence_absent()
  end

  @doc "The duplicate decision over the emergence-id query result."
  def emergence_absent({:ok, []}), do: :ok
  def emergence_absent({:ok, [_ | _]}), do: {:error, "duplicate_emergence"}
  def emergence_absent({:error, _} = error), do: error

  defp write_emergence(record) do
    row = emergence_row(record)

    Ledger.exec(
      "INSERT INTO continuum_cognitiveos_emergences (emergence_id, superposition_id, node_id, graph_id, " <>
        "kind, transition_seq, emerged_branch_id, emerged_state, question, evidence_ref, weights_json, " <>
        "decision_trace_json, spacetime_collapse_id, emergence_receipt_id) VALUES (" <>
        "#{lit(row["emergence_id"])}, #{lit(row["superposition_id"])}, #{lit(row["node_id"])}, " <>
        "#{lit(row["graph_id"])}, #{lit(row["kind"])}, #{num(row["transition_seq"])}, " <>
        "#{lit(row["emerged_branch_id"])}, #{lit(row["emerged_state"])}, #{lit(row["question"])}, " <>
        "#{lit(row["evidence_ref"])}, #{lit(row["weights_json"])}, #{lit(row["decision_trace_json"])}, " <>
        "#{lit(row["spacetime_collapse_id"])}, #{lit(row["emergence_receipt_id"])})"
    )
  end

  @doc "Insert a report row (the optional §8.1 cache)."
  def insert_report(report) do
    row = report_row(report)

    Ledger.exec(
      "INSERT INTO continuum_cognitiveos_reports (superposition_id, snapshot_seq, report_kind, report_json) " <>
        "VALUES (#{lit(row["superposition_id"])}, #{num(row["snapshot_seq"])}, #{lit(row["report_kind"])}, " <>
        "#{lit(row["report_json"])})"
    )
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp num(value) when is_integer(value), do: Integer.to_string(value)
end
